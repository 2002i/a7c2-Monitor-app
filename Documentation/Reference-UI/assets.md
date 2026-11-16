# 参考 UI 素材记录

使用内置 `image_gen.imagegen`，没有调用 CLI/API fallback。

项目使用的最终素材：

- `A7C2/Resources/Assets.xcassets/StudioCoast.imageset/image.png`：提取并重建海岸日落照片，作为可编辑的示例原片。并非源截图中照片的原始像素文件。
- `A7C2/Resources/Assets.xcassets/StudioMountain.imageset/image.png`：提取并重建暗色雪山背景，供未连接首页使用。

未使用整张参考截图作为页面背景。文字、图标、按钮、滑块与取景框均为原生视图。后续功能完善已移除静态示波器和技术编码演示文案：示例原片同样进入真实渲染器，缩略图和所有示波器从实际图片生成，色轮和分级进入真实配方。示例仅驻留内存，用户保存 / 导出时才创建图库记录。顶部显示实际图片信息，不将 JPEG 伪装为 S-Log3。

## 海岸图最终提示词

Use case: precise-object-edit. Asset: clean source photograph for a native camera editing app. Extract and reconstruct ONLY the large coastal sunset photograph in the supplied reference, filling the entire output with the photograph in a 16:9 landscape. Remove ALL user interface, borders, lettering, camera badges, histogram graphs, scope windows, corner guides, buttons, toolbar, sidebar and thumbnail strips. Preserve precisely the depicted scene and composition of the large photo: brilliant orange sunset sun near left third at horizon, blue ocean and jagged black rocks, receding coastal headlands in middle right, green sloping cliff on upper right, richly detailed yellow flowers and pink blossoms in foreground right, orange and rose clouds across blue sky. Inpaint photo where UI obscured it; do not depict any UI. Match the original photographic appearance and framing as closely as possible. Output ONLY a clean photographic asset, no framing or text.

## 山景图最终提示词

Use case: precise-object-edit. Asset type: background photograph for native app disconnected camera screen. Extract and reconstruct ONLY the dark atmospheric mountain landscape background from the supplied reference, fill a 16:9 landscape frame. Remove absolutely all interface components, Chinese/English text, buttons, viewfinder borders, icons, capsules, symbols, green lights, focus markers. Preserve mountain scene composition exactly: deep navy dusk sky filling upper half, orange twilight low on far left horizon, moody cloud-covered valleys, a dramatic craggy snow-capped ridge at right third lit warm orange by last sunlight, near-black mountain slopes at bottom, subtle soft fog across bottom-left. Dark quiet photographic quality, deep navy charcoal cyan shadows, muted orange peak. The image itself should remain a naturally legible photograph; app will add its own dark overlay. No interface, no text, no marks or frames, output ONLY the clean mountain photo.

另评估了一个低饱和海岸源图变体，因过于平淡未用于项目。最终项目继续使用上方第一版海岸素材。
