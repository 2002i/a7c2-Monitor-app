package mobile

import (
	"bytes"
	"encoding/json"
	"github.com/knallli/alpha2go/ptpip"
	"github.com/knallli/alpha2go/ptpip/ptpiptest"
	"testing"
)

func TestBodyShutterCanBeDetectedAndDownloadedWithoutAnotherShutter(t *testing.T) {
	s, server := fakeClient(t)
	if _, err := s.Properties(); err != nil {
		t.Fatal(err)
	}
	if n := s.PendingImageCount(); n != 0 {
		t.Fatalf("initial pending %d", n)
	}
	// Simulates a new shot queued by a physical button, outside mobile Capture.
	if err := s.c.SonyCapture(s.ctx, false); err != nil {
		t.Fatal(err)
	}
	presses := len(server.Controls())
	if _, err := s.Properties(); err != nil {
		t.Fatal(err)
	}
	if n := s.PendingImageCount(); n < 1 {
		t.Fatalf("missing body shot: %d", n)
	}
	data, err := s.DownloadPending()
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(data, ptpiptest.CapturedImage) {
		t.Fatal("not the captured object")
	}
	if len(server.Controls()) != presses {
		t.Fatal("sync fired shutter")
	}
	if _, err := s.Properties(); err != nil {
		t.Fatal(err)
	}
	if n := s.PendingImageCount(); n != 0 {
		t.Fatalf("queue did not clear: %d", n)
	}
}

func TestPendingQueueUnknownAndNotYetReady(t *testing.T) {
	s, _ := fakeClient(t)
	if s.PendingImageCount() != -1 {
		t.Fatal("unreported queue must be unknown")
	}
	s.props[ptpip.SonyPropCapturedImages] = ptpip.SonyProp{Current: ptpip.SonyValue{Int: 2}}
	if s.PendingImageCount() != 0 {
		t.Fatal("not ready must not start transfer")
	}
	s.props[ptpip.SonyPropCapturedImages] = ptpip.SonyProp{Current: ptpip.SonyValue{Int: 0x8000}}
	if s.PendingImageCount() != 1 {
		t.Fatal("ready zero count must be receivable")
	}
}

func TestCardListThumbnailAndDownloadDoNotFireShutter(t *testing.T) {
	s, server := fakeClient(t, "DSC00001.JPG")
	result, err := s.Contents(0)
	if err != nil {
		t.Fatal(err)
	}
	var page struct {
		Files []mediaFile `json:"files"`
		Next  int64       `json:"next"`
	}
	if err := json.Unmarshal([]byte(result), &page); err != nil {
		t.Fatal(err)
	}
	if len(page.Files) != 1 || page.Next != 0 {
		t.Fatalf("unexpected page: %+v", page)
	}
	thumbnail, err := s.Thumbnail(page.Files[0].Key)
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(thumbnail, ptpiptest.CompressedData(ptpip.SonyThumbnail)) {
		t.Fatal("wrong thumbnail")
	}
	image, err := s.DownloadContent(page.Files[0].Key)
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(image, ptpiptest.CapturedImage) {
		t.Fatal("wrong original")
	}
	if len(server.Controls()) != 0 || server.Xfer9212.Load() != 0 {
		t.Fatal("card browsing changed shooting state")
	}
}
