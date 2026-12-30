# 贡献指南

请先阅读[版权说明](COPYRIGHT.md)。当前未选定开源协议，提交外部贡献前请与维护者确认授权方式。不要提交个人签名配置。日常开发使用调试构建即可。

[主仓库](https://github.com/hrhuang123/MultiNest)公开可读，任何人都可以克隆和拉取代码。只有仓库所有者可以直接推送。外部贡献者请在个人 Fork 中创建分支，再向主仓库的 `main` 分支提交 Pull Request，由维护者审核合并。

## 新增平台模板

编辑 [templates/sites.json](templates/sites.json)，在数组中追加一项。

```json
{"id":"example","name":"示例","url":"https://example.org/","category":"工具","color":"14786E"}
```

- 使用唯一、稳定的小写 ID。首页必须为 HTTPS 公开入口。颜色为六位十六进制 RGB 值。
- 模板只包含展示信息和地址。请勿加入脚本、登录凭证、跟踪参数或个人专属链接。
- 核对域名和跳转目的地。已有平台保留用户添加时的地址。模板域名变更需要单独设计迁移和用户确认。
- 按[网站图标维护说明](MAINTENANCE.md)补充官方图标、来源地址和域名映射。
- 运行 `flutter test test/migration_test.dart test/favicon_test.dart`，再用空白测试配置从「添加平台」打开网站，检查首页、登录和返回首页。

## 修改代码

提交前先运行 `python3 tool/check_release.py` 检查候选文件和历史存储标识，再运行 `dart format lib test`、`flutter analyze lib test` 和 `flutter test`。涉及原生浏览器时，按[维护手册](MAINTENANCE.md)验证对应平台。说明改动范围、已验证平台、仍未验证的行为及数据兼容性。功能、构建流程或存储格式变化时同步更新相关 Markdown 文件。

## 反馈问题

提供客户端版本、系统、浏览器引擎版本、复现步骤和预期结果。使用测试账号，遮盖邮箱、备注、URL 查询参数和网页内容。不要上传真实账号目录、偏好设置、Cookie、验证码、令牌、签名文件或完整网络日志。
