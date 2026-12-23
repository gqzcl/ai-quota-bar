# Agent 开发规范

- 当代码改动完成后，在最后编译并重启本地服务，不需要等用户主动提出重启请求。
- 当功能改动后，需要更新相关文档，包括但不限于用户手册、开发文档、API 文档等。
- 当代码完成修改后，主动提交到 Git 仓库，并推送到 GitHub 远端。

## 本项目常用命令

```bash
# 运行单元测试
swift test

# Release 构建并打包 dist/AI Quota Bar.app
bash scripts/build_app.sh

# 结束旧进程、覆盖安装并重启本地菜单栏应用
pkill -x AIQuotaBar || true
rm -rf "/Applications/AI Quota Bar.app" && cp -R "dist/AI Quota Bar.app" "/Applications/AI Quota Bar.app"
open "/Applications/AI Quota Bar.app"
```
