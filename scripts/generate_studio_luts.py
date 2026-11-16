"""Generate original creative sRGB looks (not camera Log conversions or film emulations)."""
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent / 'A7C2/Resources/LUTs'
LOOKS = {
    '电影暖': (1.06, 1.00, .90, .02, .95),
    '电影冷': (.91, 1.02, 1.09, .01, .88),
    '日系清新': (1.02, 1.03, 1.02, .045, .80),
    '暖金': (1.10, 1.02, .85, .015, 1.02),
    '经典黑白': (1.0, 1.0, 1.0, .015, 0.0),
}

def generate():
    ROOT.mkdir(parents=True, exist_ok=True)
    for name, (rr, gg, bb, lift, saturation) in LOOKS.items():
        lines = [f'TITLE "{name}"', '# Original A7C2 creative look, sRGB input. Not a Log conversion.', 'LUT_3D_SIZE 17']
        for b in range(17):
            for g in range(17):
                for r in range(17):
                    rgb = [r / 16, g / 16, b / 16]
                    luma = sum(v * w for v, w in zip(rgb, (.2126, .7152, .0722)))
                    rgb = [luma + (v - luma) * saturation for v in rgb]
                    rgb = [(v * scale) * (1 - lift) + lift for v, scale in zip(rgb, (rr, gg, bb))]
                    lines.append(' '.join(f'{max(0, min(1, v)):.6f}' for v in rgb))
        (ROOT / f'{name}.cube').write_text('\n'.join(lines) + '\n')

if __name__ == '__main__':
    generate()
