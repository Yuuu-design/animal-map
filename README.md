# animal-map

《樱花车站》街景 → **Godot 4.7** 的 1:1 迁移工程。原项目是程序化的 Three.js 场景（樱花车站街道、电车、踏切、行人、花瓣），本工程把它整份搬到 Godot 里，并在其中一栋双层民宅（W3，书店左边）内部做了「主人 + 两只拉布拉多生前同住的家」，带宠物交互系统。

## 环境

- Godot **4.7 stable**（Forward+，D3D12/Vulkan 均可）
- 主场景：`res://scenes/main.tscn`

## 首次运行（重要）

场景几何被打包成 `data/geo.bin`（196 MB）。它**不在仓库里**（超过 GitHub 单文件 100 MB 上限，走 LFS 还会吃掉每月 1 GB 下载配额），放在 Release 附件里：

- 下载页：<https://github.com/Yuuu-design/animal-map/releases/tag/v0.1-assets>
- 直链：<https://github.com/Yuuu-design/animal-map/releases/download/v0.1-assets/geo.bin>

解压/下载后放到 `data/geo.bin`：

```bash
curl -L -o data/geo.bin https://github.com/Yuuu-design/animal-map/releases/download/v0.1-assets/geo.bin
```

放好后再用 Godot 打开工程，否则世界会加载不出来（日志里 `[bundle]` 会报找不到文件）。

贴图（`data/tex*`）和音效（`audio/*.wav`）已在仓库内，走 Git LFS，clone 前先装 LFS：

```bash
git lfs install
git clone https://github.com/Yuuu-design/animal-map.git
```

## 目录

| 路径 | 说明 |
| --- | --- |
| `scenes/` | 主场景 `main.tscn` |
| `scripts/` | 全部逻辑：`world_root.gd`（世界装配/后处理/画质）、`bundle.gd`（geo.bin 加载）、`player.gd`（移动与碰撞）、`home_w3.gd`（W3 室内）、`pets.gd` / `pet.gd`（宠物）、`rail.gd`（电车）、`daynight.gd` 等 |
| `shaders/` | toon 着色、后处理（描边/泛光/调色）、灯晕、花瓣 |
| `data/` | `geo.bin`（不进库）+ 贴图 |
| `audio/` | 25 路离线渲染音效与环境声 |
| `docs/` | `迁移对照表.md`（逐系统对照原 Three.js 实现）、`家的规划.md`（住宅方案与缺陷记录） |
| `tools/` | 导出/调试脚本（`sync_to_animal_map.ps1` 等） |
| `addons/godot_ai` | MCP 联调用插件，可删 |

## 操作

| 键 | 功能 |
| --- | --- |
| `WASD` / 鼠标 | 移动 / 视角 |
| `E` | 靠近门时开/关门；对着宠物长按 0.8 s 抚摸 |
| `G` / `H` / `Tab` | 投喂 / 放收玩具 / 宠物状态面板 |
| `N` | 昼夜切换 |
| `F` | 飞行 |
| `R` | 回到出生点 |
| `1`–`5` | 预设机位 |
| `F5` | 切换画质（low / mid / high） |

## 调试开关（环境变量）

`SAKURA_NOHOME`（不建室内，看原始建筑）、`SAKURA_OLDPOST`、`SAKURA_NOPUNCH`（不挖门洞）、`SAKURA_DOORTEST`（开门跑图）、`SAKURA_PROBE`（打印地面高度）、`SAKURA_NOPETALGPU` 等，细节见 `docs/迁移对照表.md` 第 13–15 章。

跑无头截图（Windows）：

```powershell
$env:APPDATA="D:\animal-map\_appdata"; $env:LOCALAPPDATA="D:\animal-map\_localappdata"
& "D:\Godot\Godot_v4.7-stable_win64.exe\Godot_v4.7-stable_win64_console.exe" --path D:\animal-map `
  --resolution 560x315 -- --shot=D:\animal-map\shots\x.png --shotframe=40 `
  --pose=-7.90,28.25,90,0,2.55 --quality=low
```

## 协作约定

- 大二进制（`data/geo.bin`）不进库，需要时走 Release；截图目录 `shots/` 不入库，避免仓库膨胀。
- 改动后请附一张跑图截图 + `SCRIPT ERROR` 检查结果，方便 review。
- 坐标系与常数（墙内面 `IX0/IX1`、楼层 `F1/F2`、门框 `DOOR_Z0/Z1` 等）集中在 `scripts/home_w3.gd` 顶部，改动前先看 `docs/家的规划.md` 第 3 节。
