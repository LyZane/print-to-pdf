# 官网部署与恢复

官网使用静态文件、Nginx 和 acme.sh，不依赖 Node.js 或数据库。默认域名为 `print-to-pdf.app`，服务器为 `root@8.163.131.168`，网站根目录为 `/root/data/print_to_pdf_website/current`。

## 日常发布

在项目根目录执行：

```sh
./Website/deploy/deploy.sh
```

脚本使用正式域名重新生成 19 种语言页面，将版本上传到 `releases/`，再原子切换 `current` 符号链接。旧版本保留在服务器上，可立即回滚。

可通过 `SERVER`、`DOMAIN` 和 `REMOTE_ROOT` 环境变量覆盖默认值。

## 新服务器恢复

1. 将域名 A 记录指向新服务器，安装并启动 Nginx，开放 80 和 443 端口。
2. 获取本仓库并进入项目根目录。
3. 首次配置 HTTPS：

```sh
ACME_EMAIL="证书提醒邮箱" ./Website/deploy/setup_server.sh
./Website/deploy/deploy.sh
```

服务器已有 acme.sh 时无需设置 `ACME_EMAIL`。脚本只新增当前域名的 `/etc/nginx/conf.d/print-to-pdf.app.conf` 和 `/etc/nginx/ssl/print-to-pdf.app/`，不修改其他站点。证书使用 Let's Encrypt，acme.sh 定时任务自动续期，续期后执行已保存的 Nginx 检查及重载命令。

## 回滚

在服务器上选择一个保留的发布目录，然后执行：

```sh
ln -sfn /root/data/print_to_pdf_website/releases/发布目录名 /root/data/print_to_pdf_website/current.next
mv -Tf /root/data/print_to_pdf_website/current.next /root/data/print_to_pdf_website/current
nginx -t && systemctl reload nginx
```

## 需要备份的内容

网站静态文件和部署脚本均可由 Git 仓库重建。迁移时还需备份 `/root/.acme.sh`，以保留 ACME 账号及证书续期元数据；若无法备份，也可以在新服务器重新申请证书。Nginx 模板同时保存在仓库 `Website/deploy/` 和服务器网站目录的 `deploy/` 中。
