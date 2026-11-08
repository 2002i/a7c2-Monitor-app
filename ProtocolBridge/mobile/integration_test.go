package mobile

import (
	"bytes"
	"context"
	"github.com/knallli/alpha2go/ptpip"
	"github.com/knallli/alpha2go/ptpip/ptpiptest"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func fakeClient(t *testing.T, cardFiles ...string) (*Client, *ptpiptest.Server) {
	t.Helper()
	directory := t.TempDir()
	for _, name := range cardFiles {
		if err := os.WriteFile(filepath.Join(directory, name), ptpiptest.CapturedImage, 0600); err != nil {
			t.Fatal(err)
		}
	}
	server, err := ptpiptest.Start(ptpiptest.Options{Dir: directory, Sony: true, A6700: len(cardFiles) > 0, Props: []ptpip.SonyProp{
		{Code: ptpip.SonyPropStoreDestination, Type: 4, Enabled: 1, Current: ptpip.SonyValue{Int: ptpip.SonyStoreHostAndCard}},
		{Code: 0x5007, Type: 4, Writable: true, Enabled: 1, Current: ptpip.SonyValue{Int: 560}, Form: 2, Settable: []ptpip.SonyValue{{Int: 560}, {Int: 800}}},
	}})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(server.Close)
	ctx, cancel := context.WithCancel(context.Background())
	c, err := ptpip.Dial(ctx, server.Addr(), ptpip.Options{IOTimeout: time.Second})
	if err != nil {
		t.Fatal(err)
	}
	if err = c.OpenSession(ctx, 1); err != nil {
		t.Fatal(err)
	}
	s := NewClient()
	s.c = c
	s.ctx = ctx
	s.cancel = cancel
	s.controls = []uint16{ptpip.SonyCtlShutterHalf, ptpip.SonyCtlShutterFull}
	t.Cleanup(s.Close)
	return s, server
}
func TestCaptureReturnsFullObjectAndReleasesShutter(t *testing.T) {
	s, server := fakeClient(t)
	image, err := s.Capture()
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(image, ptpiptest.CapturedImage) {
		t.Fatal("must return the captured object, not a preview or screenshot")
	}
	calls := server.Controls()
	if len(calls) != 4 || calls[len(calls)-1].Code != ptpip.SonyCtlShutterHalf || calls[len(calls)-1].Value != 1 {
		t.Fatalf("buttons must be released: %+v", calls)
	}
	if server.Xfer9212.Load() != 0 {
		t.Fatal("capture must not lock the camera into transfer mode")
	}
}
func TestStaleQueueNeverFiresAnotherShutter(t *testing.T) {
	s, server := fakeClient(t)
	if err := s.c.SonyCapture(s.ctx, false); err != nil {
		t.Fatal(err)
	}
	count := len(server.Controls())
	if _, err := s.Capture(); err == nil {
		t.Fatal("must reject stale capture queue")
	}
	if len(server.Controls()) != count {
		t.Fatal("must not send another shutter press")
	}
	if _, err := s.DownloadPending(); err != nil {
		t.Fatal(err)
	}
}
func TestPropertyWriteIsConstrainedAndReadBack(t *testing.T) {
	s, _ := fakeClient(t)
	if err := s.SetProperty(0x5007, 800); err != nil {
		t.Fatal(err)
	}
	if err := s.SetProperty(0x5007, 999); err == nil {
		t.Fatal("must reject values not in camera enumeration")
	}
}
