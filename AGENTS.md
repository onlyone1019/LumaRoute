# LumaRoute 项目约定

## UI 基准

本约定适用于本仓库内所有 AI 的功能开发、问题修复和重构。

- 用户于 2026-10-16 确认当前原生扁平化新版 UI 为设计基准：`codex/ui-native-redesign` 的 `7f5f17b` 及其后续已认可版本 `7dc0828`。后续以用户进一步认可的版本为准。
- 修改功能时，沿用现有页面布局、留白、字体层级、侧栏比例、配色和控件样式；只调整实现该功能所需的界面范围，不得将样式恢复为早期版本。
- 优先复用 `Sources/LumaRoute/Views/Shell.swift`、`Theme.swift`、`Controls.swift` 中的现有布局、主题和控件，以及相关页面组件。新增控件应遵循同一套视觉规则。
- 涉及 UI 时，先查看相关页面与共享组件；需要视觉参考时查看 `docs/images/` 中的新版截图。整体视觉方向的调整仅在用户明确要求时进行。
- 完成涉及 UI 的修改前，检查受影响页面，确认功能改动保留现有视觉风格，没有引入非预期的布局或样式变化。

## macOS 人机界面规范（HIG）与 UI 门禁

以下规则基于 Apple macOS HIG 与本项目原生设计体系，所有涉及 `Sources/LumaRoute/Views/` 与应用菜单的新增或修改必须遵守：

- **选值与动作菜单严格区分**：
  - 选值型下拉控件（互斥选项，选中后按钮文字显示当前值）统一使用 `LumaPicker`（上下双箭头 `↕`，同组固定等宽对齐）。
  - 动作型下拉菜单（点开执行命令，执行后标题不变）统一使用 `LumaActionMenu`（单个向下箭头 `⌄`，自适应紧凑宽度）。禁止在 `Controls.swift` 之外直接调用 `LumaMenu`。
  - 行尾低频或包含删除的更多操作使用 `…`（`ellipsis`）无边框 `Menu`。
- **扁平色阶分层与阴影克制**：
  - 页面内卡片、列表、分组仅用底色阶（`LumaPalette.card`、`LumaPalette.tile`）与 `RowDivider()` 区分层级，不得给正文卡片添加 `.shadow(...)`。
  - `.shadow(...)` 仅允许用于真正浮于页面之上的毛玻璃悬浮层（如 `Shell.swift` 中的 `BusyBanner`、`NoticeToast`）。
- **弹窗、表单与对齐规范**：
  - 弹窗统一使用 `VStack(alignment: .leading, spacing: 16~18)`、外边距 `.padding(24)` 和 `.font(.title2.bold())` 标题；表单行放进 `SettingsGroup` + `NativeRow` + `RowDivider()`，不在视图中使用原生 `Form { ... }`。
  - 同一 `SettingsGroup` 内竖排的多个 `LumaPicker` 必须使用相同宽度，保持左边缘对齐；不得在 `Panel` 内再叠加重复的容器内边距。
  - 弹窗底部按钮统一左「取消/关闭」（`.keyboardShortcut(.cancelAction)`）、右蓝色主操作（`.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)`）。
  - 会弹出表单或文件选择器的菜单/入口命令标题末尾加 `…`（如 `添加订阅…`、`创建备份…`）。
- **安全、破坏性操作与交互反馈**：
  - 密码等凭据在主界面默认掩码显示，提供切换明文按钮与复制按钮。
  - 立即生效且不可撤销的删除操作必须声明 `role: .destructive`（收进 `…` 菜单或垃圾桶图标）并配确认 `.alert`，禁止使用普通文字 `Button("删除")`。
  - 复制操作完成后给出 `store.notice` 反馈；未保存草稿状态提示使用橙色（`.orange`）并在无改动时禁用「撤销 / 应用」。
  - 详情侧栏或 Inspector 面板（如连接详情、日志详情）必须提供右上角 `×` 关闭按钮。
- **字号与数字格式**：
  - 正文统一采用固定字号层级（`14 / 13 / 12pt`，弹窗标题 `.title2.bold()`），避免混用 `.headline` / `.callout` / `.caption`。
  - 端口号等整数展示使用 `Text(verbatim: ...)` 或 `.number.grouping(.never)`，防止本地化千分位逗号（如 `7,890`）。
- **自动化门禁**：
  - 修改 UI 后必须运行 `python3 -B script/check_ui_hig.py`（已接入 `script/check_staged_changes.py` 与 `.githooks/pre-commit`，与 `script/check_file_line_limits.py` 一并执行）。

## 任务结束后的产物清理

- 每次测试、构建、性能分析或发版结束后，在最终回复前完成清理；这是用户已授权的常规收尾步骤。
- 临时文件集中放入本次任务独立的 `work/` 子目录。验证结束并记录必要结论后，删除本次任务的测试数据、应用备份、下载与解压副本、性能采样及其他临时产物；需交付的报告先保存到约定位置。
- 本次任务全部构建、测试、打包及校验完成后清理 `.build/` 编译缓存。先确认没有其他任务使用相关目录；仍在使用的产物留待使用结束后清理。
- `dist/` 仅保留最新已验证版本的发布包（两种架构、校验文件和源码归档）及对应应用包，保留源码和必要运行资源。新版验证完成后再删除旧版；新版失败时保留上一已验证版本。
- 清理范围仅限确认用途的生成产物；保留项目源码、测试脚本、文档、Git 历史、用户配置及其他任务仍需使用的文件。遇到权限阻碍，清理其余内容并明确列出残留。
- 清理后检查目录占用和 `git status`，确认源码及保留的最新发布文件完整，并在最终回复中简要说明清理结果。
