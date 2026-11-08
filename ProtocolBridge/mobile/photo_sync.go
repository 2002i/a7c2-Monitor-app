package mobile

import (
	"context"
	"errors"
	"github.com/knallli/alpha2go/ptpip"
	"time"
)

// PendingImageCount uses the descriptor refreshed by Properties, avoiding a
// second poll transaction. -1 means the camera has not reported queue status.
func (s *Client) PendingImageCount() int {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.c == nil {
		return -1
	}
	p, ok := s.props[ptpip.SonyPropCapturedImages]
	if !ok {
		return -1
	}
	if p.Current.Int&0x8000 == 0 {
		return 0
	}
	return max(1, int(p.Current.Int&0x7fff))
}

// Thumbnail uses the camera's compressed content API, not a full photo
// download. A missing/unsupported thumbnail never consumes a capture queue.
func (s *Client) Thumbnail(key string) ([]byte, error) {
	c, root, err := s.session()
	if err != nil {
		return nil, err
	}
	s.mu.Lock()
	file, ok := s.files[key]
	s.mu.Unlock()
	if !ok {
		return nil, errors.New("请重新读取相机文件列表")
	}
	ctx, cancel := context.WithTimeout(root, 10*time.Second)
	defer cancel()
	output := &limitedBuffer{max: 4 << 20}
	_, err = c.SonyGetContentsCompressed(ctx, 1, file.ContentID, file.FileID, ptpip.SonyThumbnail, output)
	if err != nil {
		return nil, err
	}
	return output.Bytes(), nil
}
