# 双区验收 · 仅限独立调试工程

Mac 解压打开 RawDepthProbe.xcodeproj，选择自己的签名团队和唯一 Bundle ID，连接带 LiDAR 的 iPhone，Debug ▶。不拍照、不传轨迹、坐标或日志。

1. 横置，手机顶部朝左。用尺和支架固定首帧后摄镜头，保持水平，正对前方 1 m 两区中点。以镜头为准而不是屏幕中心。左 15 cm 放一根竖直细枝，右 15 cm 空着。两区各宽16、高40、深16 cm，背景、支架和标尺均退出两区，背景至少在盒子后方20 cm。先从侧面及正面核对；无法确定方向、距离或对准就记 U。不要看结果后改标签。
2. 开始，首帧锁定提示后平移20–30 cm，保持方向。A 哑光背景，B 仅在右区后方换反光板，C 移走枝条两边都空。各做3次，重新对齐，保留失败记录。C 左区点少的警告符合预期；不得作为有枝成功样本。
3. 标记 T 仅有枝、E 确定为空、M 混有其他实物、U 不确定。跟踪失败、异常漂移、标签不明、误放或摇晃均不纳入成效比较。每行只抄界面数字，不发截图。

```
组 A/B/C | 次 1/2/3 | 对齐 是/否 | 移动合格 是/否 | 完成/中断 | 毫秒 __
左 T/E/M/U：优胜 __ 严格 __ 建议补回 __ 支持补回 __ 最终 __
右 T/E/M/U：优胜 __ 严格 __ 建议补回 __ 支持补回 __ 最终 __
判定：计数异常 / 空区误补 / 无有效对照 / 待复测
```

同一次同一区比较：最终=严格+支持，支持≤建议，严格+建议≤优胜。否则计数异常。E 有支持补回即空区误补，暂停上线；严格本身留在 E 的点另记。E 优胜为零不能验证抗误补；T 优胜不足10或建议为零不能证明补回有效。T 增量也可能是重影。分别按组、标签列出所有次数及有效次数，不合并分母，不称为召回率、准确率或独立回波。

## Engineering reproduction

Run `bash tools/region_audit/run.sh` from checkout. Synthetic Linux Swift 6.0.3 at faba99a: 72 rigid frame face probes, invalid basis, ring wrap and strict / geometry identity checks. Counts are per box, not unique physical objects. Two identical columns attached below the boxes differ only by their assigned truth. A single-view ghost retains 1/20 vs twig 20/20; persistent ghost retains **20/20** too (blocked). Medium witness or stationary control 1/20 each. Lateral registration shift 4 mm gives 40/40 in each box (voxel split); 6 and 9 mm give 0/40. These intentional stress failures prevent interpreting more retained points as better reconstruction.
