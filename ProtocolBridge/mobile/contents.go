package mobile

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"time"
)

type mediaFile struct {
	Key       string `json:"key"`
	ContentID uint32 `json:"contentID"`
	FileID    uint16 `json:"fileID"`
	Name      string `json:"name"`
	Size      uint64 `json:"size"`
	Format    uint32 `json:"format"`
	Created   string `json:"created"`
	HasVideo  bool   `json:"hasVideo,omitempty"`
	HasAudio  bool   `json:"hasAudio,omitempty"`
}

// Contents reads at most one page (100 shots) from slot 1, without locking the
// camera into contents-transfer mode. No delete or format API is exported.
func (s *Client) Contents(after int64) (string, error) {
	c, root, e := s.session()
	if e != nil {
		return "", e
	}
	if after < 0 {
		return "", errors.New("分页标识无效")
	}
	ctx, cancel := context.WithTimeout(root, 30*time.Second)
	defer cancel()
	if after == 0 {
		dates, e := c.SonyGetCapturedDateList(ctx, 1)
		if e != nil {
			return "", e
		}
		if len(dates) == 0 {
			return `{"files":[],"next":0}`, nil
		}
	}
	contents, e := c.SonyGetContentsInfoList(ctx, 1, uint64(after))
	if e != nil {
		return "", e
	}
	files := []mediaFile{}
	next := int64(0)
	for _, content := range contents {
		for _, f := range content.Files {
			files = append(files, mediaFile{Key: fmt.Sprintf("%d-%d", content.ID, f.ID), ContentID: content.ID, FileID: f.ID, Name: f.Path, Size: f.Size, Format: f.Format, Created: content.CreatedUTC.Format(time.RFC3339), HasVideo: f.HasVideo, HasAudio: f.HasAudio})
		}
	}
	if len(contents) == 100 {
		next = contents[len(contents)-1].CreatedUTC.UnixMilli()
		if next <= after {
			return "", errors.New("相机分页标识没有前进")
		}
	}
	s.mu.Lock()
	if s.c != c || s.ctx != root {
		s.mu.Unlock()
		return "", errors.New("相机会话已改变，请重新读取列表")
	}
	if after == 0 {
		s.files = make(map[string]mediaFile)
	}
	for _, f := range files {
		s.files[f.Key] = f
	}
	s.mu.Unlock()
	b, e := json.Marshal(map[string]any{"files": files, "next": next})
	return string(b), e
}
func (s *Client) DownloadContent(key string) ([]byte, error) {
	c, root, _, finish, e := s.beginTransfer()
	if e != nil {
		return nil, e
	}
	defer finish()
	s.mu.Lock()
	file, ok := s.files[key]
	s.mu.Unlock()
	if !ok {
		return nil, errors.New("请重新读取相机文件列表")
	}
	if file.Format != 0x3801 && file.Format != 0xB110 {
		return nil, errors.New("目前仅支持下载 JPEG 和 HEIF 照片")
	}
	if file.Size > 80<<20 {
		return nil, errors.New("照片超过 80 MB 上限")
	}
	ctx, cancel := context.WithTimeout(root, 2*time.Minute)
	defer cancel()
	b := &limitedBuffer{max: 80 << 20}
	_, e = c.SonyDownloadContentFile(ctx, 1, file.ContentID, file.FileID, file.Size, b, nil)
	if e != nil {
		return nil, e
	}
	return b.Bytes(), nil
}
