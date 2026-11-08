package mobile

import (
	"context"
	"errors"
	"io"
	"sync/atomic"
	"testing"
	"time"

	"github.com/knallli/alpha2go/ptpip"
)

type testLiveView struct {
	next   func() (ptpip.SonyLiveViewFrame, error)
	closed atomic.Bool
}

func (r *testLiveView) Next() (ptpip.SonyLiveViewFrame, error) { return r.next() }
func (r *testLiveView) Close() error                           { r.closed.Store(true); return nil }

func shortLivePolicy() liveViewPolicy {
	return liveViewPolicy{openTimeout: 200 * time.Millisecond, frameTimeout: 60 * time.Millisecond, retryDelay: time.Millisecond, healthyInterval: time.Hour, retries: 2}
}
func waitLive(t *testing.T, condition func() bool) {
	t.Helper()
	deadline := time.Now().Add(2 * time.Second)
	for time.Now().Before(deadline) {
		if condition() {
			return
		}
		time.Sleep(time.Millisecond)
	}
	t.Fatal("live-view condition did not complete")
}
func frameThenWait(ctx context.Context, value byte) *testLiveView {
	sent := false
	return &testLiveView{next: func() (ptpip.SonyLiveViewFrame, error) {
		if !sent {
			sent = true
			return ptpip.SonyLiveViewFrame{JPEG: []byte{value}}, nil
		}
		<-ctx.Done()
		return ptpip.SonyLiveViewFrame{}, ctx.Err()
	}}
}

func TestLiveViewReturnsOnlyNewFramesAndRecoversAfterTimeout(t *testing.T) {
	s := NewClient()
	defer s.StopLiveView()
	var opened atomic.Int32
	policy := shortLivePolicy()
	err := s.startLiveView(context.Background(), func(ctx context.Context) (liveViewReader, error) {
		n := opened.Add(1)
		return frameThenWait(ctx, byte(n)), nil
	}, policy)
	if err != nil {
		t.Fatal(err)
	}
	waitLive(t, func() bool { f, _ := s.LatestFrame(); return len(f) == 1 && f[0] == 1 })
	if f, err := s.LatestFrame(); err != nil || len(f) != 0 {
		t.Fatal("cached frame must not appear fresh", f, err)
	}
	waitLive(t, func() bool { f, err := s.LatestFrame(); return err == nil && len(f) == 1 && f[0] == 2 })
	if opened.Load() != 2 {
		t.Fatal("timeout should reopen only the receiver")
	}
}

func TestLiveViewFailureRecoveryIsBoundedAndClearsFrame(t *testing.T) {
	s := NewClient()
	defer s.StopLiveView()
	var opened atomic.Int32
	err := s.startLiveView(context.Background(), func(ctx context.Context) (liveViewReader, error) {
		opened.Add(1)
		return &testLiveView{next: func() (ptpip.SonyLiveViewFrame, error) { return ptpip.SonyLiveViewFrame{}, io.EOF }}, nil
	}, shortLivePolicy())
	if err != nil {
		t.Fatal(err)
	}
	waitLive(t, func() bool { _, err := s.LatestFrame(); return err != nil })
	if opened.Load() != 3 {
		t.Fatalf("expected initial open plus two retries, got %d", opened.Load())
	}
	s.mu.Lock()
	cached := len(s.frame)
	s.mu.Unlock()
	if cached != 0 {
		t.Fatal("failed receiver must not retain a frozen image")
	}
}

func TestLiveViewOpenFailuresRetryThenReturnError(t *testing.T) {
	s := NewClient()
	defer s.StopLiveView()
	var opened atomic.Int32
	err := s.startLiveView(context.Background(), func(context.Context) (liveViewReader, error) {
		opened.Add(1)
		return nil, errors.New("HTTP unavailable")
	}, shortLivePolicy())
	if err == nil || opened.Load() != 3 {
		t.Fatal("bounded opening failure must reach caller", opened.Load(), err)
	}
}

func TestCanceledLiveViewCannotOverwriteReplacement(t *testing.T) {
	s := NewClient()
	defer s.StopLiveView()
	releaseOld := make(chan struct{})
	policy := shortLivePolicy()
	policy.openTimeout = time.Second
	policy.frameTimeout = time.Second
	old := &testLiveView{next: func() (ptpip.SonyLiveViewFrame, error) {
		<-releaseOld
		return ptpip.SonyLiveViewFrame{JPEG: []byte{99}}, nil
	}}
	if err := s.startLiveView(context.Background(), func(context.Context) (liveViewReader, error) { return old, nil }, policy); err != nil {
		t.Fatal(err)
	}
	if err := s.startLiveView(context.Background(), func(ctx context.Context) (liveViewReader, error) { return frameThenWait(ctx, 2), nil }, policy); err != nil {
		t.Fatal(err)
	}
	close(releaseOld)
	waitLive(t, func() bool { return old.closed.Load() })
	waitLive(t, func() bool {
		f, err := s.LatestFrame()
		if err != nil {
			t.Fatal("old failure replaced new stream", err)
		}
		if len(f) == 1 && f[0] == 99 {
			t.Fatal("old worker published into replacement")
		}
		return len(f) == 1 && f[0] == 2
	})
	s.StopLiveView()
	if f, err := s.LatestFrame(); err != nil || len(f) != 0 {
		t.Fatal("stop must clear state", f, err)
	}
}

func TestLatestFrameDiscardsAgedUndeliveredImage(t *testing.T) {
	s := NewClient()
	s.frame = []byte{1}
	s.frameAt = time.Now().Add(-cameraLiveViewPolicy.frameTimeout - time.Second)
	if f, err := s.LatestFrame(); err != nil || len(f) != 0 {
		t.Fatal("stale image returned", f, err)
	}
}

func TestLiveViewMetadataDoesNotKeepFrameWatchdogAlive(t *testing.T) {
	s := NewClient()
	defer s.StopLiveView()
	var opened atomic.Int32
	policy := shortLivePolicy()
	policy.openTimeout = 10 * time.Millisecond
	if err := s.startLiveView(context.Background(), func(ctx context.Context) (liveViewReader, error) {
		opened.Add(1)
		return &testLiveView{next: func() (ptpip.SonyLiveViewFrame, error) {
			select {
			case <-ctx.Done():
				return ptpip.SonyLiveViewFrame{}, ctx.Err()
			case <-time.After(time.Millisecond):
				return ptpip.SonyLiveViewFrame{Meta: []byte{1}}, nil
			}
		}}, nil
	}, policy); err != nil {
		t.Fatal(err)
	}
	waitLive(t, func() bool { _, err := s.LatestFrame(); return err != nil })
	if opened.Load() != 3 {
		t.Fatal("metadata-only stream must time out and exhaust retries")
	}
}
