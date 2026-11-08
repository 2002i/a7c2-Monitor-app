package mobile

import (
	"context"
	"fmt"
	"time"

	"github.com/knallli/alpha2go/ptpip"
)

type propertyReadbackPolicy struct {
	attempts int
	interval time.Duration
}

// A successful write response can precede the property's updated descriptor.
// Poll only reads: never replay the write, including when verification fails.
// The caller's context bounds the whole write/readback operation.
func writeAndVerifyProperty(ctx context.Context, code uint16, requested int64,
	write func(context.Context) error,
	read func(context.Context) ([]ptpip.SonyProp, error), policy propertyReadbackPolicy) error {
	if err := ctx.Err(); err != nil {
		return err
	}
	if err := write(ctx); err != nil {
		return fmt.Errorf("参数 0x%04X 写入失败（请求 %d / 0x%X）: %w", code, requested, requested, err)
	}
	attempts := max(1, policy.attempts)
	actual := "机身未返回此参数"
	for attempt := 0; attempt < attempts; attempt++ {
		if err := ctx.Err(); err != nil {
			return fmt.Errorf("参数 0x%04X 已发送，回读已取消；请核对机身当前值: %w", code, err)
		}
		props, err := read(ctx)
		if err != nil {
			return fmt.Errorf("参数 0x%04X 已发送，读取结果失败（请求 %d / 0x%X）: %w", code, requested, requested, err)
		}
		if err := ctx.Err(); err != nil {
			return fmt.Errorf("参数 0x%04X 已发送，回读已取消；请核对机身当前值: %w", code, err)
		}
		actual = "机身未返回此参数"
		for _, p := range props {
			if p.Code != code {
				continue
			}
			actual = fmt.Sprintf("%d / 0x%X", p.Current.Int, p.Current.Int)
			if equivalentPropertyValue(code, requested, p.Current.Int) {
				return nil
			}
			break
		}
		if attempt+1 < attempts {
			select {
			case <-ctx.Done():
				return fmt.Errorf("参数 0x%04X 已发送，等待回读已取消；请核对机身当前值: %w", code, ctx.Err())
			case <-time.After(policy.interval):
			}
		}
	}
	return fmt.Errorf("参数 0x%04X 回读未确认：请求 %d / 0x%X，机身返回 %s。未重复写入，请检查机身模式、镜头限制或自动曝光设置", code, requested, requested, actual)
}

func equivalentPropertyValue(code uint16, requested, actual int64) bool {
	if requested == actual {
		return true
	}
	// Sony shutter speed is a 16-bit numerator / 16-bit denominator pair.
	// Equivalent fractions express the same exposure. Zero/sentinel values
	// (including BULB) and any out-of-range representation require exact match.
	if code != 0xD20D || requested < 0 || actual < 0 || requested > 0xffffffff || actual > 0xffffffff {
		return false
	}
	rn, rd := requested>>16, requested&0xffff
	an, ad := actual>>16, actual&0xffff
	return rn > 0 && rd > 0 && an > 0 && ad > 0 && rn*ad == an*rd
}
