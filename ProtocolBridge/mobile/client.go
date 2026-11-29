// Package mobile exposes a narrow, bounded camera API to Swift via gomobile.
// The transport is alpha2go (Apache-2.0), not MonitorPlus code.
package mobile

import (
	"bytes"
	"context"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/knallli/alpha2go/propdb"
	"github.com/knallli/alpha2go/ptpip"
)

// Client is one authenticated command/event session. Close interrupts all IO.
type Client struct {
	mu                 sync.Mutex
	c                  *ptpip.Client
	ssh                *ptpip.SSHDialer
	cancel             context.CancelFunc
	ctx                context.Context
	controls           []uint16
	props              ptpip.SonyProps
	frame              []byte
	liveError          string
	liveCancel         context.CancelFunc
	liveDone           chan struct{}
	liveGeneration     uint64
	frameAt            time.Time
	files              map[string]mediaFile
	transferCancel     context.CancelFunc
	transferGeneration uint64
	transferBytes      int64
}

func NewClient() *Client {
	return &Client{props: make(ptpip.SonyProps), files: make(map[string]mediaFile)}
}

// Connect never disables authentication. Empty user chooses an already-open
// direct PTP/IP service; otherwise fingerprint verification precedes password.
func (s *Client) Connect(host, user, password, fingerprint, guid string) (result string, err error) {
	s.Close()
	if strings.TrimSpace(host) == "" || strings.ContainsAny(host, "/ \t\r\n") {
		return "", errors.New("请输入相机 IP 或主机名")
	}
	root, cancel := context.WithCancel(context.Background())
	s.mu.Lock()
	s.ctx = root
	s.cancel = cancel
	s.props = make(ptpip.SonyProps)
	s.mu.Unlock()
	defer func() {
		if err != nil {
			s.Close()
		}
	}()
	ctx, done := context.WithTimeout(root, 25*time.Second)
	defer done()
	options := ptpip.Options{Name: "A7C2", IOTimeout: 12 * time.Second}
	raw, err := hex.DecodeString(strings.ReplaceAll(guid, "-", ""))
	if err != nil || len(raw) != 16 {
		return "", errors.New("连接设备标识无效")
	}
	copy(options.GUID[:], raw)
	if user != "" {
		if password == "" || fingerprint == "" {
			return "", errors.New("请填写相机显示的用户名、密码和 SHA256 指纹")
		}
		dialer := ptpip.NewSSHDialer(ptpip.SSHConfig{User: user, Password: password, Fingerprint: fingerprint})
		s.mu.Lock()
		s.ssh = dialer
		s.mu.Unlock()
		options.DialContext = dialer.DialContext
	}
	c, err := ptpip.Dial(ctx, net.JoinHostPort(host, "15740"), options)
	if err != nil {
		return "", fmt.Errorf("相机会话连接失败: %w", err)
	}
	s.mu.Lock()
	s.c = c
	s.mu.Unlock()
	di, err := c.GetDeviceInfo(ctx)
	if err != nil {
		return "", err
	}
	if !di.IsSony() {
		return "", errors.New("回应设备不是 Sony PTP 相机")
	}
	if err = c.OpenSession(ctx, 1); err != nil {
		return "", err
	}
	ext, err := c.SonyHandshake(ctx)
	if err != nil {
		return "", fmt.Errorf("Sony 协议初始化失败: %w", err)
	}
	ps, err := c.SonyGetProps(ctx, false)
	if err != nil {
		return "", err
	}
	s.mu.Lock()
	s.controls = ext.Controls
	s.props.Update(ps)
	s.mu.Unlock()
	// Continuously drain events. Transactions remain serialized by ptpip.Client.
	go func() {
		for range c.Events() {
		}
	}()
	info := map[string]any{"model": di.Model, "firmware": di.DeviceVersion, "protocol": ext.ProtocolVersion,
		"capture":  slices.Contains(ext.Controls, uint16(ptpip.SonyCtlShutterFull)),
		"movie":    slices.Contains(ext.Controls, uint16(ptpip.SonyCtlMovie)),
		"touch":    slices.Contains(ext.Controls, uint16(ptpip.SonyCtlAFAreaPosition)),
		"liveView": false}
	for _, p := range ps {
		if p.Code == ptpip.SonyPropLiveViewURL && p.Current.Str != "" {
			info["liveView"] = true
		}
	}
	b, err := json.Marshal(info)
	return string(b), err
}

func (s *Client) session() (*ptpip.Client, context.Context, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.c == nil {
		return nil, nil, errors.New("相机未连接")
	}
	select {
	case <-s.c.Done():
		return nil, nil, errors.New("相机连接已中断")
	default:
	}
	return s.c, s.ctx, nil
}

func (s *Client) Close() {
	s.mu.Lock()
	cancel, lc, tc, c, ssh := s.cancel, s.liveCancel, s.transferCancel, s.c, s.ssh
	s.transferCancel = nil
	s.transferGeneration++
	s.transferBytes = 0
	s.files = make(map[string]mediaFile)
	s.cancel = nil
	s.liveCancel = nil
	s.liveGeneration++
	s.liveDone = nil
	s.liveError = ""
	s.frameAt = time.Time{}
	s.c = nil
	s.ssh = nil
	s.frame = nil
	s.mu.Unlock()
	if cancel != nil {
		cancel()
	}
	if tc != nil {
		tc()
	}
	if lc != nil {
		lc()
	}
	if c != nil {
		c.Close()
	}
	if ssh != nil {
		ssh.Close()
	}
}

// Property exposes only scalar camera settings, without live URLs or credentials.
type property struct {
	Code     uint16  `json:"code"`
	Name     string  `json:"name"`
	Group    string  `json:"group"`
	Current  int64   `json:"current"`
	Writable bool    `json:"writable"`
	Values   []int64 `json:"values"`
}

var extraNames = map[uint16]string{0xD0DF: "快门类型", 0xD20D: "快门速度", 0xD21E: "ISO", 0xD20F: "色温", 0xD22C: "对焦区域", 0xD222: "照片保存位置", 0xD268: "传输照片尺寸", 0xD269: "传输文件格式"}

func exposed(p ptpip.SonyProp) (string, string, bool) {
	if name, ok := extraNames[p.Code]; ok {
		return name, "Camera", true
	}
	if i, ok := propdb.Lookup(p.Code); ok && i.Danger == propdb.None {
		switch i.Group {
		case "Exposure", "Focus", "White balance", "Drive", "Image":
			return i.Name, i.Group, true
		}
	}
	return "", "", false
}
func allowed(p ptpip.SonyProp, value int64) bool {
	if !p.Writable || p.Enabled != 1 || p.Type < 1 || p.Type > 8 {
		return false
	}
	switch p.Form {
	case 2:
		return slices.ContainsFunc(p.Settable, func(v ptpip.SonyValue) bool { return v.Int == value })
	case 1:
		return p.Step.Int > 0 && value >= p.Min.Int && value <= p.Max.Int && (value-p.Min.Int)%p.Step.Int == 0
	}
	return false
}

func (s *Client) Properties() (string, error) {
	c, root, err := s.session()
	if err != nil {
		return "", err
	}
	ctx, cancel := context.WithTimeout(root, 15*time.Second)
	defer cancel()
	ps, err := c.SonyGetProps(ctx, false)
	if err != nil {
		return "", err
	}
	// Some firmware omits the capture queue from the all-properties reply.
	// Query the known single descriptor without changing camera state.
	if !slices.ContainsFunc(ps, func(p ptpip.SonyProp) bool { return p.Code == ptpip.SonyPropCapturedImages }) {
		if pending, e := c.SonyGetProp(ctx, ptpip.SonyPropCapturedImages); e == nil {
			ps = append(ps, pending)
		}
	}
	s.mu.Lock()
	delete(s.props, ptpip.SonyPropCapturedImages)
	s.props.Update(ps)
	s.mu.Unlock()
	out := []property{}
	for _, p := range ps {
		name, group, ok := exposed(p)
		if !ok || p.Type < 1 || p.Type > 8 {
			continue
		}
		values := []int64{}
		if p.Form == 2 {
			for _, v := range p.Settable {
				values = append(values, v.Int)
			}
		}
		if p.Form == 1 && p.Step.Int > 0 {
			for v := p.Min.Int; v <= p.Max.Int && len(values) < 1000; v += p.Step.Int {
				values = append(values, v)
				if v > p.Max.Int-p.Step.Int {
					break
				}
			}
		}
		out = append(out, property{p.Code, name, group, p.Current.Int, p.Writable && p.Enabled == 1 && len(values) > 0, values})
	}
	b, err := json.Marshal(out)
	return string(b), err
}

// SetProperty re-queries constraints, writes, then verifies by reading back.
func (s *Client) SetProperty(code int, value int64) error {
	c, root, err := s.session()
	if err != nil {
		return err
	}
	ctx, cancel := context.WithTimeout(root, 20*time.Second)
	defer cancel()
	ps, err := c.SonyGetProps(ctx, false)
	if err != nil {
		return err
	}
	var found *ptpip.SonyProp
	for i := range ps {
		if int(ps[i].Code) == code {
			found = &ps[i]
			break
		}
	}
	if found == nil {
		return errors.New("相机未报告此参数")
	}
	if _, _, ok := exposed(*found); !ok || !allowed(*found, value) {
		return errors.New("当前机身模式或镜头不允许此参数值")
	}
	return writeAndVerifyProperty(ctx, found.Code, value,
		func(ctx context.Context) error {
			return c.SonySetProp(ctx, found.Code, found.Type, ptpip.SonyValue{Int: value})
		},
		func(ctx context.Context) ([]ptpip.SonyProp, error) {
			values, readErr := c.SonyGetProps(ctx, false)
			if readErr == nil {
				s.mu.Lock()
				s.props.Update(values)
				s.mu.Unlock()
			}
			return values, readErr
		}, propertyReadbackPolicy{attempts: 12, interval: 200 * time.Millisecond})
}

// Capture refuses stale queued images. The caller can download them explicitly.
// The shutter may have fired if a later transfer step fails; never auto-retry it.
func (s *Client) Capture() ([]byte, error) {
	c, root, _, finish, err := s.beginTransfer()
	if err != nil {
		return nil, err
	}
	defer finish()
	ctx, cancel := context.WithTimeout(root, 90*time.Second)
	defer cancel()
	if err := s.triggerCapture(ctx, c); err != nil {
		return nil, err
	}
	return receiveImage(ctx, c)
}

// Both byte-buffer and file APIs call this exactly once. Never retry a shutter
// after a later transfer failure; an existing queue is always downloaded first.
func (s *Client) triggerCapture(ctx context.Context, c *ptpip.Client) error {
	s.mu.Lock()
	supported := s.c == c && slices.Contains(s.controls, uint16(ptpip.SonyCtlShutterFull))
	s.mu.Unlock()
	if !supported {
		return errors.New("相机未报告遥控快门能力")
	}
	ready, _, err := capturedPending(ctx, c)
	if err != nil {
		return err
	}
	if ready {
		return errors.New("相机有待传照片，请先点“同步待传照片”，避免将旧照片当作新拍摄")
	}
	ps, err := c.SonyGetProps(ctx, false)
	if err != nil {
		return err
	}
	var destination *ptpip.SonyProp
	for i := range ps {
		if ps[i].Code == ptpip.SonyPropStoreDestination {
			destination = &ps[i]
			break
		}
	}
	if destination == nil || destination.Current.Int&1 == 0 {
		return errors.New("请在相机参数中将照片保存位置设为手机或相机与手机")
	}
	if err = c.SonyCapture(ctx, true); err != nil {
		return fmt.Errorf("快门命令失败，勿自动重复拍摄: %w", err)
	}
	for {
		ready, _, err = capturedPending(ctx, c)
		if err != nil {
			return fmt.Errorf("快门已发送，照片检测失败: %w", err)
		}
		if ready {
			break
		}
		select {
		case <-ctx.Done():
			return errors.New("快门已发送，等待照片超时；请检查机身，勿重复触发")
		case <-time.After(250 * time.Millisecond):
		}
	}
	return nil
}

func (s *Client) DownloadPending() ([]byte, error) {
	c, root, _, finish, err := s.beginTransfer()
	if err != nil {
		return nil, err
	}
	defer finish()
	ctx, cancel := context.WithTimeout(root, 90*time.Second)
	defer cancel()
	ready, _, err := capturedPending(ctx, c)
	if err != nil {
		return nil, err
	}
	if !ready {
		return nil, errors.New("没有待传照片")
	}
	return receiveImage(ctx, c)
}

type limitedBuffer struct {
	bytes.Buffer
	max int
}

func (b *limitedBuffer) Write(p []byte) (int, error) {
	if len(p) > b.max-b.Len() {
		return 0, errors.New("照片超过 80 MB 上限")
	}
	return b.Buffer.Write(p)
}

// Prefer the single-property request when available, with an explicit fallback
// for firmware that only exposes the older all-properties operation.
func capturedPending(ctx context.Context, c *ptpip.Client) (bool, int, error) {
	ready, count, err := c.SonyCapturedPending(ctx)
	if err == nil {
		return ready, count, nil
	}
	if !ptpip.IsCode(err, ptpip.RespOperationNotSupported) {
		return false, 0, err
	}
	props, err := c.SonyGetProps(ctx, false)
	if err != nil {
		return false, 0, err
	}
	for _, p := range props {
		if p.Code == ptpip.SonyPropCapturedImages {
			return p.Current.Int&0x8000 != 0, int(p.Current.Int & 0x7fff), nil
		}
	}
	return false, 0, errors.New("相机未报告待传照片状态")
}

func receiveImage(ctx context.Context, c *ptpip.Client) ([]byte, error) {
	info, e := c.GetObjectInfo(ctx, 0xFFFFC001)
	if e != nil {
		return nil, e
	}
	if info.ObjectFormat != 0x3801 && info.ObjectFormat != 0xB110 {
		return nil, errors.New("待传文件不是 JPEG/HEIF。当前同步暂不支持 RAW，请选择 JPEG 拍摄格式")
	}
	if info.CompressedSize > 80<<20 {
		return nil, errors.New("待传照片超过 80 MB 上限")
	}
	b := &limitedBuffer{max: 80 << 20}
	_, e = c.GetObject(ctx, 0xFFFFC001, b, nil)
	if e != nil {
		return nil, e
	}
	return b.Bytes(), nil
}

func (s *Client) Touch(x, y int) error {
	c, root, e := s.session()
	if e != nil {
		return e
	}
	if x < 0 || x > 640 || y < 0 || y > 480 {
		return errors.New("对焦坐标无效")
	}
	s.mu.Lock()
	ok := slices.Contains(s.controls, uint16(ptpip.SonyCtlAFAreaPosition))
	s.mu.Unlock()
	if !ok {
		return errors.New("相机未报告移动对焦点能力")
	}
	ctx, cancel := context.WithTimeout(root, 8*time.Second)
	defer cancel()
	return c.SonyControl(ctx, ptpip.SonyCtlAFAreaPosition, 6, ptpip.SonyValue{Int: int64(x<<16 | y)})
}
func (s *Client) ToggleMovie() error {
	c, root, e := s.session()
	if e != nil {
		return e
	}
	s.mu.Lock()
	ok := slices.Contains(s.controls, uint16(ptpip.SonyCtlMovie))
	s.mu.Unlock()
	if !ok {
		return errors.New("相机未报告录像控制能力")
	}
	ctx, cancel := context.WithTimeout(root, 8*time.Second)
	defer cancel()
	return c.SonyToggleMovie(ctx)
}

// Ensure limiter stays an io.Writer even if implementation changes.
var _ io.Writer = (*limitedBuffer)(nil)
