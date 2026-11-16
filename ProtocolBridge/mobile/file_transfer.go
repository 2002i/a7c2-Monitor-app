package mobile

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"github.com/knallli/alpha2go/ptpip"
	"io"
	"math"
	"os"
	"path/filepath"
	"strings"
	"time"
)

type originalMetadata struct {
	Name    string `json:"name"`
	Format  uint32 `json:"format"`
	Size    uint64 `json:"size"`
	Created string `json:"created,omitempty"`
}

// One transfer owns this exact session. Old callbacks cannot clear or update a
// transfer created after Close/reconnect.
func (s *Client) beginTransfer() (*ptpip.Client, context.Context, func(int64), func(), error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.c == nil || s.ctx == nil {
		return nil, nil, nil, nil, errors.New("相机未连接")
	}
	select {
	case <-s.c.Done():
		return nil, nil, nil, nil, errors.New("相机连接已中断")
	default:
	}
	if s.transferCancel != nil {
		return nil, nil, nil, nil, errors.New("已有原文件传输进行中，请等待完成或取消")
	}
	ctx, cancel := context.WithCancel(s.ctx)
	s.transferCancel = cancel
	s.transferGeneration++
	generation := s.transferGeneration
	s.transferBytes = 0
	progress := func(n int64) {
		s.mu.Lock()
		defer s.mu.Unlock()
		if s.transferGeneration == generation {
			s.transferBytes = n
		}
	}
	finish := func() {
		s.mu.Lock()
		if s.transferGeneration == generation {
			s.transferCancel = nil
		}
		s.mu.Unlock()
		cancel()
	}
	return s.c, ctx, progress, finish, nil
}

// TransferProgress reports bytes actually written in the current/last transfer.
func (s *Client) TransferProgress() int64 { s.mu.Lock(); defer s.mu.Unlock(); return s.transferBytes }

// PTP/IP cancellation may close the command socket to avoid reusing a partially
// consumed transaction; the caller then reconnects before another operation.
func (s *Client) CancelTransfer() {
	s.mu.Lock()
	cancel := s.transferCancel
	s.mu.Unlock()
	if cancel != nil {
		cancel()
	}
}

// Stream any listed original (RAW, video and sidecars included) without decoding
// or re-encoding it and without the legacy byte-buffer API's 80 MB limit.
func (s *Client) DownloadContentToFile(key, destination string) error {
	c, ctx, progress, finish, err := s.beginTransfer()
	if err != nil {
		return err
	}
	defer finish()
	s.mu.Lock()
	file, ok := s.files[key]
	same := s.c == c
	s.mu.Unlock()
	if !ok || !same {
		return errors.New("请重新读取相机文件列表")
	}
	_, err = writeOriginal(ctx, destination, file.Size, progress, func(w io.Writer) (int64, error) {
		return c.SonyDownloadContentFile(ctx, 1, file.ContentID, file.FileID, file.Size, w, nil)
	})
	return err
}
func (s *Client) CaptureToFile(destination string) (string, error) {
	c, ctx, progress, finish, err := s.beginTransfer()
	if err != nil {
		return "", err
	}
	defer finish()
	if err := checkDestination(destination); err != nil {
		return "", err
	}
	captureCtx, cancel := context.WithTimeout(ctx, 90*time.Second)
	err = s.triggerCapture(captureCtx, c)
	cancel()
	if err != nil {
		return "", err
	}
	return receiveOriginal(ctx, c, destination, progress)
}
func (s *Client) DownloadPendingToFile(destination string) (string, error) {
	c, ctx, progress, finish, err := s.beginTransfer()
	if err != nil {
		return "", err
	}
	defer finish()
	ready, _, err := capturedPending(ctx, c)
	if err != nil {
		return "", err
	}
	if !ready {
		return "", errors.New("没有待传照片")
	}
	return receiveOriginal(ctx, c, destination, progress)
}
func receiveOriginal(ctx context.Context, c *ptpip.Client, destination string, progress func(int64)) (string, error) {
	const handle = 0xFFFFC001
	info, err := c.GetObjectInfo(ctx, handle)
	if err != nil {
		return "", err
	}
	expected := uint64(info.CompressedSize)
	// Standard ObjectInfo uses a 32-bit size; FFFFFFFF denotes a larger object.
	if info.CompressedSize == math.MaxUint32 {
		expected = math.MaxUint64
	}
	n, err := writeOriginal(ctx, destination, expected, progress, func(w io.Writer) (int64, error) { return c.GetObject(ctx, handle, w, nil) })
	if err != nil {
		return "", err
	}
	metadata := originalMetadata{Name: filepath.Base(strings.ReplaceAll(info.Filename, "\\", "/")), Format: uint32(info.ObjectFormat), Size: uint64(n), Created: info.CaptureDate}
	encoded, err := json.Marshal(metadata)
	return string(encoded), err
}
func checkDestination(destination string) error {
	if strings.TrimSpace(destination) == "" {
		return errors.New("下载目标路径为空")
	}
	if _, err := os.Lstat(destination); !os.IsNotExist(err) {
		if err != nil {
			return err
		}
		return errors.New("下载目标已经存在，未覆盖原文件")
	}
	// Reject an unwritable/missing directory before sending a shutter command.
	probe, err := os.CreateTemp(filepath.Dir(destination), ".a7c2-write-check-*")
	if err != nil {
		return err
	}
	name := probe.Name()
	closeErr := probe.Close()
	removeErr := os.Remove(name)
	if closeErr != nil {
		return closeErr
	}
	return removeErr
}

type originalWriter struct {
	ctx      context.Context
	file     io.Writer
	expected uint64
	written  int64
	progress func(int64)
}

func (w *originalWriter) Write(p []byte) (int, error) {
	if err := w.ctx.Err(); err != nil {
		return 0, err
	}
	if uint64(len(p)) > w.expected-uint64(w.written) {
		return 0, errors.New("相机返回的数据超过声明的原文件大小")
	}
	n, err := w.file.Write(p)
	w.written += int64(n)
	if w.progress != nil {
		w.progress(w.written)
	}
	if err == nil && n != len(p) {
		err = io.ErrShortWrite
	}
	return n, err
}
func writeOriginal(ctx context.Context, destination string, expected uint64, progress func(int64), transfer func(io.Writer) (int64, error)) (written int64, err error) {
	if expected == 0 {
		return 0, errors.New("相机原文件为空")
	}
	if expected != math.MaxUint64 && expected > math.MaxInt64 {
		return 0, errors.New("原文件大小无效")
	}
	if err := ctx.Err(); err != nil {
		return 0, err
	}
	file, err := os.OpenFile(destination, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0600)
	if err != nil {
		return 0, err
	}
	defer func() {
		closeErr := file.Close()
		if err == nil {
			err = closeErr
		}
		if err != nil {
			_ = os.Remove(destination)
		}
	}()
	writer := &originalWriter{ctx: ctx, file: file, expected: expected, progress: progress}
	n, err := transfer(writer)
	if err != nil {
		return writer.written, err
	}
	if err := ctx.Err(); err != nil {
		return writer.written, err
	}
	if n != writer.written || n <= 0 || (expected != math.MaxUint64 && uint64(n) != expected) {
		return writer.written, fmt.Errorf("原文件接收不完整：实际 %d 字节，预期 %d 字节", writer.written, expected)
	}
	if err := file.Sync(); err != nil {
		return writer.written, err
	}
	if err := ctx.Err(); err != nil {
		return writer.written, err
	}
	return writer.written, nil
}
