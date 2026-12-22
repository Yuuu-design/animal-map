# 回归报告

- 时间：2026-12-22 10:07
- 命令：`powershell -NoProfile -ExecutionPolicy Bypass -File tools\run_regression.ps1`
- 结果：**11/11 PASS**
- 说明：脚本默认把日志放到临时目录，成功后会清理；要保留日志加 `-KeepLogs`，要跑性能/导入加 `-WithBench` / `-WithImport`。

| 用例 | 覆盖 | 结果 | 用时 |
|---|---|---|---|
| unit_gameplay | 门沿触发、roomTone 淡入淡出 | PASS | 0.9s |
| unit_texture_lod | 4096→2048→1024→4096、小图不变 | PASS | 1.9s |
| unit_hud | Quality 点击循环、H 隐藏 HUD | PASS | 0.7s |
| quality_switch | 全场景加载后运行时切 mid/low/high 并重绑材质 | PASS | 4.5s |
| load | 3211 节点、44 个音频流、HUD/脚本加载 | PASS | 3.9s |
| cycle | 130 s 固定步长，完整 120 s 电车周期、konbini、鸟/町、老妇人往返 | PASS | 85.9s |
| petdemo | `SAKURA_PETDEMO=1`，狗叫/呜咽/咀嚼/抚摸/爪步 | PASS | 19.8s |
| home | 玩家在 W3 室内：室内构建 + roomTone | PASS | 6.7s |
| night | `--time=night` | PASS | 5.8s |
| quality_mid | `--quality=mid` | PASS | 6.5s |
| quality_low | `--quality=low` | PASS | 6.5s |

## 性能复测（2026-12-22，1280×720，`--bench=5`，含当前室内/宠物内容）

| 档位 | fps | draw calls | primitives | video mem | static mem |
|---|---|---|---|---|---|
| high | 7.7 | 1566 | 7.92 M | 1994 MB | 649 MB |
| mid | 15.3 | 1524 | 7.75 M | 1018 MB | 649 MB |
| low | 49.5 | 922 | 4.64 M | 882 MB | 648 MB |

mid/low 的显存下降主要来自 5 张 4096² 贴图降到 2048²/1024²（`data/tex_lod2`、`data/tex_lod4`）；静态网格合批仍未做。

## 备注

- 日志检查会忽略 headless dummy 环境的已知噪声：`Failed to read the root certificate store`、`Parameter "t" is null`、`Attempting to initialize the wrong RID`、`Parameter "mem"/"mem_new" is null`（证书库与 dummy 渲染器 RID/纹理初始化）；项目脚本错误仍会让用例失败。
- `SAKURA_PETDBG=1` 时宠物调试日志会出现一条引擎 `Parameter "t" is null.`，未纳入本轮修复范围；回归默认不开该开关。
- 实际听感和 GPU 截图不在自动回归范围内，建议按 `迁移对照表.md` §16 的清单人工抽听/抽看。
