Title: Decode posters in size tiers on iOS and tvOS / iOS 与 tvOS 海报按尺寸分档解码

## Why

On the Mac a cover is already decoded at the size it is drawn (`PosterImage` reads its frame and `displayScale`, `PosterLoader.side` decodes just enough to fill it). On iOS and tvOS every cover decoded at the full 720-pixel standard, however small it was drawn: a 110x165 pt grid card on a 3x phone needs 495 pixels, a 44x66 pt row thumbnail 198, yet both decoded and held a 720-pixel bitmap against the loader's 96-entry / 48 MB cache.

## How

`PosterImage` now measures its own laid-out size on iOS and tvOS with `onGeometryChange` — the way `TVCoverImage` already measures itself, since a `GeometryReader` around every card stopped the app in a lazy grid on Apple TV (#10460, #10913) — and grows the frame to the next size tier (192/256/384/512/720/960) before handing it to the loader, so near-enough card sizes share one decode and one cache entry. The frame keeps its shape, so `side` still decodes enough to fill it whichever way the cover is cropped. A frame that already needs the full `pixels` (a full-width backdrop, a large tvOS card), or a caller asking for less than the smallest tier, decodes exactly as before. The first load waits for the measurement instead of decoding at full size and again at the tier, with a 500 ms fallback for a cover that is never laid out at a size; while a tiered decode is on its way, an untiered copy already in the cache is drawn rather than the placeholder. The Mac's resize behaviour — keep the last size's cover up, decode the new size once the frame settles — now covers rotation and split-view drags too.

## Checks

Reviewed against main @ c5f83d9c84e7d242234e9ab34ce9c49c104f2409. Not compiled yet and not tested on a real device; first-frame poster appearance and scrolling on iOS/tvOS still need device confirmation. No screenshots: nothing drawn changes size or layout, only the decoded bitmap behind it.

## 为什么

Mac 上封面已按绘制尺寸解码（`PosterImage` 读 frame 与 `displayScale`，`PosterLoader.side` 只解刚好填满的像素）。iOS 与 tvOS 上每张封面都按 720 像素标准整张解码，与绘制大小无关：3x 手机上 110x165 pt 的网格卡只需 495 像素，44x66 pt 的行缩略图只需 198，却都解码并驻留 720 像素位图，占着加载器 96 张 / 48 MB 的缓存。

## 改法

`PosterImage` 在 iOS 与 tvOS 上用 `onGeometryChange` 量测自身布局尺寸——与 `TVCoverImage` 现有量测方式相同，因为每张卡外包 `GeometryReader` 曾在 Apple TV 懒网格里让 app 停住（#10460、#10913）——再把 frame 向上落入尺寸档（192/256/384/512/720/960）交给加载器，近似尺寸的卡片共享一次解码与一条缓存。frame 保宽高比，`side` 仍解够填满、与封面裁剪方向无关。frame 本就需要整张 `pixels`（全宽 backdrop、tvOS 大卡）或调用方要求小于最小档时，与改前完全一致。首次加载等量测完成，不先解整图再解分档；从未以有尺寸布局的封面 500 ms 后按原路径加载。分档解码未到时先画缓存里已有的整图，不退回占位。Mac 原有的缩放行为——旧尺寸封面保留、frame 停稳才解新尺寸——一并覆盖旋转与分屏拖动。

## 检查

已对照 main @ c5f83d9c84e7d242234e9ab34ce9c49c104f2409 审查。尚未编译，未真机测试；iOS/tvOS 首屏海报出现与滚动仍需真机确认。无截图：绘制尺寸与布局不变，只变其后的解码位图。

Yingxia account:u_FPJN49FTZ5A5WPMWMGQ1
