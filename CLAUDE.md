# CodeShepherd

**新会话第一件事：读 [最新交接](docs/06-plans/HANDOFF-2026-12-07-1937.md)。**

项目规则见 [AGENTS.md](AGENTS.md)。

- 日常开发在 `dev` 或从 `dev` 分出的功能分支上进行。发布时把已验证的开发改动合入 `main`，并在 `main` 更新版本和分发配置。来源：2026-12-08 用户原话「do not code with main daily, the main is just used to merge from dev when release a version i think (correct me if i am wrong)」。
- 本地 `dev` 仍基于公开仓库重写前的历史时，先按交接记录把改动迁到新版 `dev`，再合入 `main`。

- ⛔ 不动：Conversation 消息输入框的文件拖入行为。所有文件（含图片）沿用原生路径插入（2026-11-26 revert，解除需用户明确说可以改）
- 来源：01a21761-a9db-7b43-b624-e56799ce88c5 第 16 轮用户原话「no, all files, include the picture, just show the path as before.」
- 保留菜单栏的 Settings 入口，指向与 App 内相同的设置中心。新增的设置界面尺寸和间距使用共享的 `Theme` token。
- 来源：2026-11-29 用户原话「do not remove the menu bar setting entry!」「use fucking token design instead of fucking magic number!」「mainatance a app-wide design system, do not fucking 随意画UI again!」
- Message 输入框须支持用 ↑ 和 ↓ 浏览当前会话的已发送消息。来源：#71 方案确认时用户原话「不止上，还有下， ok? get it done.」

历史交接见 `docs/06-plans/HANDOFF-*.md`。
