#!/usr/bin/env python3
"""生成应用图标 Resources/AppIcon.png（1024x1024）。需要 Pillow：pip install pillow"""
import sys
from PIL import Image, ImageDraw, ImageFilter, ImageChops

S = 2048  # 2x 超采样
out = sys.argv[1] if len(sys.argv) > 1 else "Resources/AppIcon.png"

def lerp(a, b, t): return tuple(int(a[i] + (b[i] - a[i]) * t) for i in range(len(a)))

def gradient(size, stops, angle_diag=True):
    w, h = size
    g = Image.new("RGBA", size)
    px = g.load()
    for y in range(h):
        for x in range(w):
            t = (x + y) / (w + h) if angle_diag else y / h
            for i in range(len(stops) - 1):
                p0, c0 = stops[i]; p1, c1 = stops[i + 1]
                if p0 <= t <= p1:
                    px[x, y] = lerp(c0, c1, (t - p0) / (p1 - p0)); break
    return g

def rrect_mask(size, box, r):
    m = Image.new("L", size, 0)
    ImageDraw.Draw(m).rounded_rectangle(box, r, fill=255)
    return m

img = Image.new("RGBA", (S, S), (0, 0, 0, 0))

# macOS 图标网格：824/1024 的圆角矩形
inset = int(S * 100 / 1024)
box = (inset, inset, S - inset, S - inset)
radius = int(S * 185 / 1024)

# 投影
shadow = Image.new("RGBA", (S, S), (0, 0, 0, 0))
ImageDraw.Draw(shadow).rounded_rectangle((box[0], box[1] + 24, box[2], box[3] + 24), radius, fill=(10, 8, 40, 150))
shadow = shadow.filter(ImageFilter.GaussianBlur(40))
img.alpha_composite(shadow)

# 背景渐变（小图算再放大，省时间）
bg = gradient((256, 256), [(0, (49, 46, 129, 255)), (0.5, (79, 70, 229, 255)), (1, (147, 51, 234, 255))])
bg = bg.resize((S, S), Image.BICUBIC)
mask = rrect_mask((S, S), box, radius)
img.paste(bg, (0, 0), mask)

# 顶部高光
hl = Image.new("RGBA", (S, S), (0, 0, 0, 0))
ImageDraw.Draw(hl).ellipse((box[0] - 600, box[1] - 1200, box[2] + 600, box[1] + 500), fill=(255, 255, 255, 22))
hl = hl.filter(ImageFilter.GaussianBlur(60))
img.alpha_composite(Image.composite(hl, Image.new("RGBA", (S, S)), mask))

d = ImageDraw.Draw(img)

# 终端卡片
cx0, cy0, cx1, cy1 = int(S * .22), int(S * .24), int(S * .80), int(S * .72)
card = Image.new("RGBA", (S, S), (0, 0, 0, 0))
cd = ImageDraw.Draw(card)
cd.rounded_rectangle((cx0, cy0 + 16, cx1, cy1 + 16), 70, fill=(8, 6, 30, 110))
card = card.filter(ImageFilter.GaussianBlur(28))
img.alpha_composite(card)
d.rounded_rectangle((cx0, cy0, cx1, cy1), 70, fill=(17, 16, 42, 235), outline=(255, 255, 255, 40), width=4)
# 标题栏小圆点
for i, c in enumerate([(255, 95, 87), (254, 188, 46), (40, 200, 64)]):
    x = cx0 + 70 + i * 62
    d.ellipse((x, cy0 + 52, x + 34, cy0 + 86), fill=c + (255,))

# 日志行：级别色块 + 文本条
rows = [((133, 232, 157), .62), ((121, 184, 255), .48), ((255, 211, 61), .70), ((255, 123, 114), .40), ((179, 146, 240), .56)]
lh = 40
ly = cy0 + 150
for i, (c, w) in enumerate(rows):
    y = ly + i * 78
    d.rounded_rectangle((cx0 + 70, y, cx0 + 70 + 70, y + lh), lh // 2, fill=c + (255,))
    d.rounded_rectangle((cx0 + 170, y, cx0 + 170 + int((cx1 - cx0 - 240) * w), y + lh), lh // 2, fill=(255, 255, 255, 70))

# 放大镜
mx, my, mr = int(S * .63), int(S * .62), int(S * .16)
glow = Image.new("RGBA", (S, S), (0, 0, 0, 0))
ImageDraw.Draw(glow).ellipse((mx - mr - 40, my - mr - 40, mx + mr + 40, my + mr + 40), fill=(56, 189, 248, 90))
glow = glow.filter(ImageFilter.GaussianBlur(50))
img.alpha_composite(glow)

# 手柄
d.line((mx + mr * .70, my + mr * .70, mx + mr * 1.40, my + mr * 1.40), fill=(15, 23, 42, 255), width=140)
d.line((mx + mr * .72, my + mr * .72, mx + mr * 1.38, my + mr * 1.38), fill=(226, 232, 240, 255), width=104)
d.ellipse((mx + mr * 1.38 - 52, my + mr * 1.38 - 52, mx + mr * 1.38 + 52, my + mr * 1.38 + 52), fill=(226, 232, 240, 255))

# 镜片：放大的高亮行
lens = Image.new("RGBA", (S, S), (0, 0, 0, 0))
ld = ImageDraw.Draw(lens)
ld.ellipse((mx - mr, my - mr, mx + mr, my + mr), fill=(20, 24, 60, 245))
bh = 92
ld.rounded_rectangle((mx - mr * .78, my - bh // 2, mx - mr * .78 + 120, my + bh // 2), bh // 2, fill=(255, 123, 114, 255))
ld.rounded_rectangle((mx - mr * .78 + 150, my - bh // 2, mx + mr * .80, my + bh // 2), bh // 2, fill=(255, 214, 10, 255))
ld.rounded_rectangle((mx - mr * .6, my - bh // 2 - 130, mx + mr * .5, my - bh // 2 - 130 + 60), 30, fill=(255, 255, 255, 60))
ld.rounded_rectangle((mx - mr * .6, my + bh // 2 + 70, mx + mr * .3, my + bh // 2 + 70 + 60), 30, fill=(255, 255, 255, 60))
lm = Image.new("L", (S, S), 0)
ImageDraw.Draw(lm).ellipse((mx - mr, my - mr, mx + mr, my + mr), fill=255)
img.alpha_composite(Image.composite(lens, Image.new("RGBA", (S, S)), lm))
# 镜片反光
sh = Image.new("RGBA", (S, S), (0, 0, 0, 0))
ImageDraw.Draw(sh).ellipse((mx - mr * .75, my - mr * .85, mx + mr * .2, my - mr * .2), fill=(255, 255, 255, 50))
sh = sh.filter(ImageFilter.GaussianBlur(18))
img.alpha_composite(Image.composite(sh, Image.new("RGBA", (S, S)), lm))
# 镜框（渐变）
ring_w = 64
ring = gradient((256, 256), [(0, (125, 211, 252, 255)), (1, (52, 211, 153, 255))]).resize((S, S), Image.BICUBIC)
rm = Image.new("L", (S, S), 0)
rd = ImageDraw.Draw(rm)
rd.ellipse((mx - mr - ring_w, my - mr - ring_w, mx + mr + ring_w, my + mr + ring_w), fill=255)
rd.ellipse((mx - mr, my - mr, mx + mr, my + mr), fill=0)
img.paste(ring, (0, 0), rm)

img = img.resize((1024, 1024), Image.LANCZOS)
img.save(out)
print("wrote", out)
