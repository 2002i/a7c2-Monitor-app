package mobile

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"github.com/knallli/alpha2go/ptpip"
	"github.com/knallli/alpha2go/ptpip/ptpiptest"
	"io"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func transferClient(t *testing.T, options ptpiptest.Options) (*Client, *ptpiptest.Server) {
	t.Helper()
	options.Sony = true
	options.Props = []ptpip.SonyProp{{Code: ptpip.SonyPropStoreDestination, Type: 4, Enabled: 1, Current: ptpip.SonyValue{Int: ptpip.SonyStoreHostAndCard}}}
	server, err := ptpiptest.Start(options)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(server.Close)
	ctx, cancel := context.WithCancel(context.Background())
	c, err := ptpip.Dial(ctx, server.Addr(), ptpip.Options{IOTimeout: 5 * time.Second})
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
func listedFiles(t *testing.T, s *Client) []mediaFile {
	t.Helper()
	text, err := s.Contents(0)
	if err != nil {
		t.Fatal(err)
	}
	var page struct {
		Files []mediaFile `json:"files"`
	}
	if err = json.Unmarshal([]byte(text), &page); err != nil {
		t.Fatal(err)
	}
	return page.Files
}
func digestFile(t *testing.T, name string) []byte {
	t.Helper()
	f, err := os.Open(name)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	h := sha256.New()
	if _, err = io.Copy(h, f); err != nil {
		t.Fatal(err)
	}
	return h.Sum(nil)
}
func TestOriginalCardRAWAndLargeVideoPreserveEveryByte(t *testing.T) {
	dir := t.TempDir()
	raw := filepath.Join(dir, "SHOT.ARW")
	data := bytes.Repeat([]byte{0x49, 0x49, 0, 0xff, 0x42}, (9<<20)/5)
	if err := os.WriteFile(raw, data, 0600); err != nil {
		t.Fatal(err)
	}
	video := filepath.Join(dir, "CLIP.MP4")
	f, err := os.Create(video)
	if err != nil {
		t.Fatal(err)
	}
	if err = f.Truncate(81 << 20); err != nil {
		t.Fatal(err)
	}
	if _, err = f.WriteAt([]byte("original-video-end"), (81<<20)-18); err != nil {
		t.Fatal(err)
	}
	f.Close()
	s, server := transferClient(t, ptpiptest.Options{Dir: dir, A6700: true})
	for _, file := range listedFiles(t, s) {
		dest := filepath.Join(t.TempDir(), "original")
		if err = s.DownloadContentToFile(file.Key, dest); err != nil {
			t.Fatal(err)
		}
		source := filepath.Join(dir, filepath.Base(file.Name))
		if !bytes.Equal(digestFile(t, source), digestFile(t, dest)) {
			t.Fatal("original bytes changed")
		}
		if s.TransferProgress() != int64(file.Size) {
			t.Fatalf("progress=%d size=%d", s.TransferProgress(), file.Size)
		}
	}
	if len(server.ContentRequests()) < 20 {
		t.Fatal("large files must use bounded chunks")
	}
	if len(server.Controls()) != 0 || server.Xfer9212.Load() != 0 {
		t.Fatal("card transfer must neither shoot nor lock camera transfer mode")
	}
}
func TestCaptureOriginalRAWMetadataAndPendingNeverReshoot(t *testing.T) {
	s, server := transferClient(t, ptpiptest.Options{Dir: t.TempDir(), CapturedName: "DSC00001.ARW", CapturedFormat: 0xB101})
	destination := filepath.Join(t.TempDir(), "capture")
	text, err := s.CaptureToFile(destination)
	if err != nil {
		t.Fatal(err)
	}
	var metadata originalMetadata
	if err = json.Unmarshal([]byte(text), &metadata); err != nil {
		t.Fatal(err)
	}
	if metadata.Name != "DSC00001.ARW" || metadata.Format != 0xB101 || metadata.Size != uint64(len(ptpiptest.CapturedImage)) {
		t.Fatalf("metadata=%+v", metadata)
	}
	data, err := os.ReadFile(destination)
	if err != nil || !bytes.Equal(data, ptpiptest.CapturedImage) {
		t.Fatal("RAW original changed", err)
	}
	if len(server.Controls()) != 4 {
		t.Fatalf("unexpected shutter commands: %d", len(server.Controls()))
	}
	if err = s.c.SonyCapture(s.ctx, false); err != nil {
		t.Fatal(err)
	}
	count := len(server.Controls())
	if _, err = s.CaptureToFile(filepath.Join(t.TempDir(), "stale")); err == nil {
		t.Fatal("must reject old capture queue")
	}
	if _, err = s.DownloadPendingToFile(filepath.Join(t.TempDir(), "pending")); err != nil {
		t.Fatal(err)
	}
	if len(server.Controls()) != count {
		t.Fatal("download retriggered shutter")
	}
}
func TestOriginalExistingDestinationFailsBeforeShutter(t *testing.T) {
	s, server := fakeClient(t)
	destination := filepath.Join(t.TempDir(), "existing")
	os.WriteFile(destination, []byte("keep"), 0600)
	if _, err := s.CaptureToFile(destination); err == nil {
		t.Fatal("must not overwrite")
	}
	if len(server.Controls()) != 0 {
		t.Fatal("must validate path before shutter")
	}
	data, _ := os.ReadFile(destination)
	if string(data) != "keep" {
		t.Fatal("overwrote existing file")
	}
}
func TestIncompleteAndCancelledFileTransfersRemovePartialFiles(t *testing.T) {
	for _, kind := range []string{"short", "oversized", "cancelled", "writer-error"} {
		t.Run(kind, func(t *testing.T) {
			ctx, cancel := context.WithCancel(context.Background())
			defer cancel()
			dest := filepath.Join(t.TempDir(), "partial")
			_, err := writeOriginal(ctx, dest, 5, nil, func(w io.Writer) (int64, error) {
				data := []byte("abc")
				if kind == "oversized" {
					data = []byte("abcdef")
				}
				n, e := w.Write(data)
				if kind == "cancelled" {
					cancel()
				}
				if kind == "writer-error" {
					return int64(n), io.ErrUnexpectedEOF
				}
				return int64(n), e
			})
			if err == nil {
				t.Fatal("incomplete transfer reported success")
			}
			if _, e := os.Stat(dest); !os.IsNotExist(e) {
				t.Fatal("partial file remains")
			}
		})
	}
}
func TestNetworkFailureCleansOriginalAndReleasesTransfer(t *testing.T) {
	dir := t.TempDir()
	os.WriteFile(filepath.Join(dir, "large.MP4"), make([]byte, 9<<20), 0600)
	s, _ := transferClient(t, ptpiptest.Options{Dir: dir, A6700: true, DropAfter: 4 << 20})
	file := listedFiles(t, s)[0]
	destination := filepath.Join(t.TempDir(), "partial")
	if err := s.DownloadContentToFile(file.Key, destination); err == nil {
		t.Fatal("network drop must fail")
	}
	if _, err := os.Stat(destination); !os.IsNotExist(err) {
		t.Fatal("partial file remains")
	}
	s.mu.Lock()
	active := s.transferCancel != nil
	s.mu.Unlock()
	if active {
		t.Fatal("failed transfer retained lock")
	}
}
func TestTransferCancelAndOldGenerationCannotAlterNewState(t *testing.T) {
	s, _ := fakeClient(t)
	_, ctx, progress, finish, err := s.beginTransfer()
	if err != nil {
		t.Fatal(err)
	}
	if _, _, _, _, err = s.beginTransfer(); err == nil {
		t.Fatal("overlapping transfer allowed")
	}
	progress(42)
	s.CancelTransfer()
	if !errors.Is(ctx.Err(), context.Canceled) {
		t.Fatal("cancel not delivered")
	}
	finish()
	_, _, nextProgress, nextFinish, err := s.beginTransfer()
	if err != nil {
		t.Fatal(err)
	}
	defer nextFinish()
	nextProgress(8)
	progress(99)
	finish()
	if s.TransferProgress() != 8 {
		t.Fatal("old progress modified new transfer")
	}
	s.mu.Lock()
	active := s.transferCancel != nil
	s.mu.Unlock()
	if !active {
		t.Fatal("old completion cleared new transfer")
	}
}
