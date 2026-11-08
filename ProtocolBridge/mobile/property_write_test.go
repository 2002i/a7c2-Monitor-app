package mobile

import (
	"context"
	"errors"
	"strings"
	"testing"

	"github.com/knallli/alpha2go/ptpip"
)

func TestPropertyWriteWaitsForDelayedApplicationWithoutRewriting(t *testing.T) {
	writes, reads := 0, 0
	err := writeAndVerifyProperty(context.Background(), 0x5007, 800,
		func(context.Context) error { writes++; return nil },
		func(context.Context) ([]ptpip.SonyProp, error) {
			reads++
			value := int64(560)
			if reads == 3 {
				value = 800
			}
			return []ptpip.SonyProp{{Code: 0x5007, Current: ptpip.SonyValue{Int: value}}}, nil
		}, propertyReadbackPolicy{attempts: 5})
	if err != nil || writes != 1 || reads != 3 {
		t.Fatalf("err=%v writes=%d reads=%d", err, writes, reads)
	}
}

func TestPropertyWriteReportsRejectedValueAfterBoundedReads(t *testing.T) {
	writes, reads := 0, 0
	err := writeAndVerifyProperty(context.Background(), 0x5007, 800,
		func(context.Context) error { writes++; return nil },
		func(context.Context) ([]ptpip.SonyProp, error) {
			reads++
			return []ptpip.SonyProp{{Code: 0x5007, Current: ptpip.SonyValue{Int: 560}}}, nil
		}, propertyReadbackPolicy{attempts: 4})
	if err == nil || writes != 1 || reads != 4 {
		t.Fatalf("err=%v writes=%d reads=%d", err, writes, reads)
	}
	for _, text := range []string{"0x5007", "800", "560"} {
		if !strings.Contains(err.Error(), text) {
			t.Errorf("missing %q in %v", text, err)
		}
	}
}

func TestPropertyVerificationAcceptsOnlyEquivalentShutterFractions(t *testing.T) {
	if !equivalentPropertyValue(0xD20D, 1<<16|250, 2<<16|500) {
		t.Fatal("equivalent fractions")
	}
	for _, values := range [][3]int64{
		{0xD20D, 1<<16 | 250, 1<<16 | 500},
		{0xD20D, 0, 1 << 16},
		{0xD20D, 1<<16 | 250, 1<<32 | 1<<16 | 250},
		{0xD21E, 100, 1<<24 | 100}, // ISO flags must not be discarded.
		{0x5007, 560, 561},
	} {
		if equivalentPropertyValue(uint16(values[0]), values[1], values[2]) {
			t.Fatalf("must not match %v", values)
		}
	}
}

func TestPropertyVerificationStopsOnWriteReadFailureOrCancellation(t *testing.T) {
	writeFailure := errors.New("write rejected")
	err := writeAndVerifyProperty(context.Background(), 0x5007, 800,
		func(context.Context) error { return writeFailure },
		func(context.Context) ([]ptpip.SonyProp, error) {
			t.Fatal("must not read after write error")
			return nil, nil
		},
		propertyReadbackPolicy{attempts: 4})
	if !errors.Is(err, writeFailure) {
		t.Fatal(err)
	}
	readFailure := errors.New("connection lost")
	reads := 0
	err = writeAndVerifyProperty(context.Background(), 0x5007, 800,
		func(context.Context) error { return nil },
		func(context.Context) ([]ptpip.SonyProp, error) { reads++; return nil, readFailure },
		propertyReadbackPolicy{attempts: 4})
	if !errors.Is(err, readFailure) || reads != 1 {
		t.Fatalf("err=%v reads=%d", err, reads)
	}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	err = writeAndVerifyProperty(ctx, 0x5007, 800,
		func(context.Context) error { t.Fatal("cancelled request must not write"); return nil },
		func(context.Context) ([]ptpip.SonyProp, error) {
			t.Fatal("cancelled request must not read")
			return nil, nil
		},
		propertyReadbackPolicy{attempts: 4})
	if !errors.Is(err, context.Canceled) {
		t.Fatal(err)
	}
}

func TestPropertyVerificationDiscardsReadThatCompletesAfterCancellation(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	writes, reads := 0, 0
	err := writeAndVerifyProperty(ctx, 0x5007, 800,
		func(context.Context) error { writes++; return nil },
		func(context.Context) ([]ptpip.SonyProp, error) {
			reads++
			cancel()
			return []ptpip.SonyProp{{Code: 0x5007, Current: ptpip.SonyValue{Int: 800}}}, nil
		}, propertyReadbackPolicy{attempts: 4})
	if !errors.Is(err, context.Canceled) || writes != 1 || reads != 1 {
		t.Fatalf("err=%v writes=%d reads=%d", err, writes, reads)
	}
}
