package mobile

import (
	"context"
	"errors"
	"fmt"
	"sync/atomic"
	"time"

	"github.com/knallli/alpha2go/ptpip"
)

type liveViewReader interface {
	Next() (ptpip.SonyLiveViewFrame, error)
	Close() error
}
type liveViewFactory func(context.Context) (liveViewReader, error)
type liveViewPolicy struct {
	openTimeout, frameTimeout, retryDelay, healthyInterval time.Duration
	retries                                                int
}

var cameraLiveViewPolicy = liveViewPolicy{
	openTimeout: 10 * time.Second, frameTimeout: 8 * time.Second,
	retryDelay: time.Second, healthyInterval: 30 * time.Second, retries: 2,
}

func (s *Client) StartLiveView() error {
	c, root, err := s.session()
	if err != nil {
		return err
	}
	return s.startLiveView(root, func(ctx context.Context) (liveViewReader, error) {
		return c.SonyOpenLiveView(ctx)
	}, cameraLiveViewPolicy)
}

// Retries only the HTTP receiver on the existing authenticated session. No
// shutter commands, session reconnects, or authentication downgrade occur here.
func (s *Client) startLiveView(root context.Context, open liveViewFactory, policy liveViewPolicy) error {
	s.StopLiveView()
	ctx, cancel := context.WithCancel(root)
	finished := make(chan struct{})
	s.mu.Lock()
	s.liveGeneration++
	generation := s.liveGeneration
	s.liveCancel, s.liveDone = cancel, finished
	s.liveError, s.frame, s.frameAt = "", nil, time.Time{}
	s.mu.Unlock()
	opened := make(chan error, 1)
	go func() {
		defer close(finished)
		signalled := false
		signalOpened := func(err error) {
			if !signalled {
				opened <- err
				signalled = true
			}
		}
		failures := 0
		for {
			started, err := s.receiveLiveView(ctx, generation, open, policy, signalOpened)
			if ctx.Err() != nil {
				s.updateLiveState(generation, nil, "")
				signalOpened(ctx.Err())
				return
			}
			// A stable stream earns a fresh recovery budget. Briefly receiving
			// one frame must not turn a permanently broken stream into a loop.
			if !started.IsZero() && time.Since(started) >= policy.healthyInterval {
				failures = 0
			}
			if err == nil {
				err = errors.New("画面接收结束")
			}
			s.updateLiveState(generation, nil, "") // never leave a frozen frame
			if failures >= policy.retries {
				failure := fmt.Errorf("实时画面中断，自动恢复未成功，请重新连接画面: %w", err)
				s.updateLiveState(generation, nil, failure.Error())
				signalOpened(failure)
				return
			}
			failures++
			timer := time.NewTimer(policy.retryDelay)
			select {
			case <-ctx.Done():
				timer.Stop()
				signalOpened(ctx.Err())
				return
			case <-timer.C:
			}
		}
	}()
	select {
	case err := <-opened:
		return err
	case <-ctx.Done():
		return ctx.Err()
	}
}

func (s *Client) receiveLiveView(root context.Context, generation uint64, open liveViewFactory, policy liveViewPolicy, opened func(error)) (firstFrame time.Time, err error) {
	ctx, cancel := context.WithCancel(root)
	var timedOut atomic.Bool
	watchdog := time.AfterFunc(policy.openTimeout, func() { timedOut.Store(true); cancel() })
	defer func() {
		watchdog.Stop()
		cancel()
		if timedOut.Load() {
			err = errors.New("相机未及时返回新的实时画面")
		}
	}()
	stream, err := open(ctx)
	if err != nil {
		return firstFrame, err
	}
	defer stream.Close()
	if ctx.Err() != nil {
		return firstFrame, ctx.Err()
	}
	opened(nil)
	for {
		frame, err := stream.Next()
		if err != nil {
			return firstFrame, err
		}
		if ctx.Err() != nil {
			return firstFrame, ctx.Err()
		}
		// Metadata-only packets do not prove that the camera is producing an
		// image. In particular, they must not keep the frame watchdog alive.
		if len(frame.JPEG) == 0 {
			continue
		}
		if firstFrame.IsZero() {
			firstFrame = time.Now()
		}
		watchdog.Reset(policy.frameTimeout)
		if !s.updateLiveState(generation, frame.JPEG, "") {
			return firstFrame, context.Canceled
		}
	}
}

func (s *Client) updateLiveState(generation uint64, frame []byte, message string) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	if generation != s.liveGeneration {
		return false
	}
	s.frame, s.liveError = frame, message
	s.frameAt = time.Time{}
	if len(frame) > 0 {
		s.frameAt = time.Now()
	}
	return true
}

func (s *Client) StopLiveView() {
	s.mu.Lock()
	cancel, done := s.liveCancel, s.liveDone
	s.liveGeneration++
	s.liveCancel, s.liveDone = nil, nil
	s.frame, s.frameAt, s.liveError = nil, time.Time{}, ""
	s.mu.Unlock()
	if cancel != nil {
		cancel()
	}
	if done != nil {
		// Generation checks protect the replacement stream even if a canceled
		// reader is slow to unwind. Do not block the UI for a network timeout.
		select {
		case <-done:
		case <-time.After(250 * time.Millisecond):
		}
	}
}

// A frame is delivered at most once. Returning a cached JPEG repeatedly hid
// stalled HTTP receivers from the app's last-frame timer and preview recorder.
func (s *Client) LatestFrame() ([]byte, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.liveError != "" {
		return nil, errors.New(s.liveError)
	}
	if len(s.frame) == 0 || time.Since(s.frameAt) > cameraLiveViewPolicy.frameTimeout {
		s.frame = nil
		return []byte{}, nil
	}
	frame := s.frame
	s.frame = nil
	return frame, nil
}
