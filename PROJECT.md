# VibeGit

> 面向 Vibe Coding 人群的轻量原生 macOS Git 驾驶舱——复刻 IntelliJ IDEA 的 Git 交互心智，彻底告别只为用 Git 而常驻数 GB 内存的 IDE。

---

## 一、项目出发点

越来越多职业开发者转用终端 AI Agent（Claude Code、Codex CLI 等）或轻量编辑器进行 Vibe Coding，不再常驻笨重的 JetBrains 全家桶。但在日常高频审阅 AI 改动、回滚错误修改、提交与切换分支时，大家依然离不开 IDEA 的 Git 体验。

**一句话定位**：**100% 兼容标准 Git + 完整复刻 IDEA Git 交互心智 + 原生级低内存 + 面向多项目/多 Worktree 并行 Vibe Coding 的轻量工作台。**

---

## 二、解决的核心痛点

1. **内存占用过大**：只为了用 Git 常驻 IDEA / GoLand，动辄占用 2~6 GB 内存，多开项目直接卡顿。
2. **VS Code / Cursor Git 体验不足**：默认扁平列表、缺乏好用的常驻 Log 视图、缺少勾选式无暂存区心智提交、缺少可编辑并排 Diff 与局部 Hunk 回滚。
3. **多仓库 / 多 Worktree 并行切换割裂**：Vibe Coding 常同时开启多个项目或用 `git worktree` 并行跑多个 Agent，缺少单窗口瞬切、后台降频释放内存的统一工作台，也缺少针对 AI 批量改动的防翻车安全网。

---

## 三、核心架构原则

1. **技术栈**：Swift 原生（SwiftUI 外壳 + AppKit 核心高频视图），Mac 端优先，追求百毫秒冷启动与极低常驻内存（目标 < 150 MB）。
2. **Git 底层读写分离（100% 标准 Git）**：
   - 写操作与网络操作（`commit`、`push`、`pull`、`checkout`、`apply`）一律调用系统 `git` CLI，天然兼容 `~/.gitconfig`、SSH Agent、GPG 签名、Git Hooks 与 LFS。
   - 读操作（`status`、`log`、`diff`、`worktree list`）异步流式解析，严禁阻塞主线程。
3. **单窗口多仓内存调度**：
   - 左侧集中管理多仓库与聚合 `git worktree`，支持 `Cmd+1..9` 快速切换。
   - 切换仓库时立即释放非激活仓库的 Log、Diff 等大缓存，仅保留轻量的分支名与变更数元数据。

---

## 四、当前开发进度

### Day 1：技术探针原型（已完成）
- [x] 初始化 SwiftPM macOS 原生工程（`VibeGit`，Swift 6 / macOS 14+）
- [x] 实现内存实时监控探针（`mach_task_info` `phys_footprint`，与活动监视器一致）
- [x] 实现异步 `GitRunner`（防 Pipe 死锁，支持 `status`、`log`、`worktree`、`workingDiff`、`commit`、`revert`、`applyReversePatch`）
- [x] 实现 `DiffParser`（Unified Diff 解析、Hunk 级回滚 Patch 生成、左右行高亮对齐）
- [x] 实现多仓单窗口低内存调度（`AppState`，切仓释放大缓存）
- [x] 实现 AppKit 高性能视图：`CommitLogTableView`（`NSTableView` 复用）与 `SideBySideDiffView`（双栏同步滚动 + 右侧可编辑工作区代码 + 增删改行高亮）
- [x] 实现 IDEA 风格主界面：左侧多仓/Worktree 栏 + 上半区勾选式 Commit 面板 + 下半区 Commit Log 与提交文件树 + 右侧并排可编辑 Diff + 顶部实时性能探针条

### Day 1 待实测验证指标
- **常驻内存**：同时添加 5 个本地仓库并来回切换，观察顶部探针条与活动监视器 `phys_footprint` 是否稳定在预期低内存区间。
- **大仓库性能**：打开万级 Commit 仓库，观察 `Log(N)` 耗时与 `NSTableView` 滚动流畅度。
- **Diff 手感**：验证并排同步滚动、右侧直接编辑保存、以及 Hunk 一键回滚手感。

### 后续路线图
- **Phase 1（V0.1 自用版）**：`FSEvents` 自动监听刷新、分支切换/新建弹窗、`Push/Pull` 操作、Commit Graph 分支连线绘制、Changelist 分组、`Cmd+K` / `Cmd+Shift+K` 等 IDEA 快捷键对齐。
- **Phase 2（Vibe Coding 杀手锏）**：AI 批量改动无感快照（轻量 Local History / 隐藏 ref）、一键创建/清理 Worktree、三栏冲突合并器、`vibegit .` 终端唤起。

---

## 五、外部 Agent 集成与 `vibegit` CLI

VibeGit 不保存任何 API Key、Token 或大模型接口配置；所有智能按钮（生成提交信息、冲突解决、报错解释）通过调用本机已登录的 Agent CLI（`claude` / `codex` / `gemini` / 自定义命令）完成，报错解释额外内置常见 Git 报错离线规则库，未配置 Agent 时自动降级为复制 Prompt。

- **工程拆分**：`VibeGitCore`（共享模型、Prompt、离线规则、运行配置存储、IPC 协议与独立 Git helper）、`VibeGit`（GUI）、`vibegit`（CLI）。
- **通信机制**：GUI 监听 `~/Library/Application Support/VibeGit/ipc.sock`（Unix Domain Socket JSON-Lines），CLI 优先读取 GUI 勾选状态与结果写回；GUI 未启动时自动降级为独立模式。
- **安装 CLI**：打包后 CLI 位于 `VibeGit.app/Contents/Helpers/vibegit`，可在「设置 → Agent 集成」一键创建 symlink 到 `~/.local/bin/vibegit`（免 sudo），并自动检测 `$PATH` 是否包含 `~/.local/bin`。
- **常用命令**：`vibegit status`、`vibegit commit context`、`vibegit commit message set`、`vibegit conflicts list/show/mark-resolved`、`vibegit error last`、`vibegit error explain set`、`vibegit run-config list/propose/add`、`vibegit prompt <commit|conflict|error>`、`vibegit agent-guide`。

---

## 六、打包为 macOS 应用

```bash
scripts/build-app.sh        # 构建 Release 并组装 → dist/VibeGit.app
open dist/VibeGit.app
```

- 产物是标准 `.app` 包：`Packaging/Info.plist` 模板 + `Packaging/AppIcon.icns`，默认 ad-hoc 签名，本机可直接运行；分发给他人需 `CODESIGN_IDENTITY="Developer ID Application: …" scripts/build-app.sh` 并做公证。
- 常用环境变量：`BUNDLE_ID`、`VIBEGIT_VERSION`、`VIBEGIT_BUILD_NUMBER`、`OUTPUT_DIR`、`CODESIGN_IDENTITY`；`scripts/build-app.sh --help` 查看全部。
- 仓库位于外置卷、且终端运行在 DSH 等受限沙箱里时加 `--staged`：先把源码快照到内置盘临时目录再构建（沙箱内的构建服务进程写不了外置卷）。
- 图标由 `scripts/make_app_icon.py` 生成（依赖 Pillow、numpy），调整配色或比例后重新运行即可。
- 偏好域：直接运行 SwiftPM 产物时 `UserDefaults` 域是可执行文件名 `VibeGit`，打包后变为 Bundle ID `com.vibegit.VibeGit`。入口 `main.swift` 会在打包版首次启动时把旧域里的设置一次性补迁过来（只补缺、不覆盖）。
