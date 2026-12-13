# 宝塔 Ubuntu 24.04 联合安装 Sub2API 与无限画布

## 安装前准备

适用于 Ubuntu 24.04、systemd、已运行宝塔 Nginx 的 amd64 或 arm64 服务器。按 Sub2API 原版安装要求，服务器需先安装并运行 PostgreSQL 15+ 和 Redis 7+。脚本不会安装、改端口或重启这两个服务。

首次打开 Sub2API 设置向导时，按原版流程填写 PostgreSQL、Redis 和管理员信息。PostgreSQL 端口通常为 `5432`，向导默认值也是 `5432`；如果不确定重装后的实际端口，可先在服务器执行 `sudo pg_lsclusters` 查看 `Port` 列，再把该端口填入向导。数据库地址通常填 `127.0.0.1`。Redis 地址和端口填写服务器上现有 Redis 服务的配置。

## 安装

命令保持 Sub2API 原版的一键安装风格。运行后会询问对外访问端口，默认 `8088`：

```bash
curl -sSL https://raw.githubusercontent.com/wq1992w/sub2api/main/deploy/install-with-canvas-bt.sh | sudo bash
```

直接回车使用默认端口。也可以预先指定端口：

```bash
curl -sSL https://raw.githubusercontent.com/wq1992w/sub2api/main/deploy/install-with-canvas-bt.sh | sudo bash -s -- --port 8089
```

Sub2API 主程序通过官方 `deploy/install.sh` 安装，首次数据库、Redis 和管理员配置由原版网页设置向导完成；联合脚本不猜测 PostgreSQL 端口，也不重装或修改数据库。为了让 Sub2API 和画布共用一个入口，主程序监听本机 `127.0.0.1:18080`，宝塔 Nginx 在所选对外端口提供 `/` 和 `/canvas/`。安装后访问 `http://服务器IP:所选端口/` 完成设置。如果服务器上已经通过原版脚本安装 Sub2API，联合脚本会复用该安装和现有数据库配置。

脚本会从源码构建去广告版 Infinite Canvas，并将其部署到 `/opt/sub2api-canvas-web`。Sub2API 文件按官方安装方式放在 `/opt/sub2api`。安装过程需要 root、软件源及 GitHub、Node.js 下载地址的网络连接，以及足够的临时磁盘空间和内存。

请在安全组和宝塔防火墙放行所选端口。IP 下首次配置后，在 Sub2API 后台手动添加自定义菜单「无限画布」。

## 后续绑定域名

1. 将域名解析到服务器，在宝塔添加域名站点并配置 HTTPS 证书。
2. 在域名站点配置反向代理，目标地址填写 `http://127.0.0.1:8088`，发送域名填写 `$host`。如果安装时选择了其他端口，目标地址同步修改。让代理接收 `/canvas/assets/` 等画布静态资源路径，并移除会优先截获这些请求的扩展名缓存规则。
3. 在实际使用的代理 location 中确认以下设置。若宝塔已生成同名请求头，请修改已有行。流式模型响应需要关闭代理缓冲。

```nginx
proxy_set_header Host $host;
proxy_set_header X-Forwarded-Proto $scheme;
proxy_set_header X-Real-IP $remote_addr;
proxy_http_version 1.1;
proxy_set_header Upgrade $http_upgrade;
proxy_set_header Connection $http_connection;
proxy_buffering off;
proxy_cache off;
proxy_read_timeout 3600s;
```

4. 打开 `https://你的域名/` 和 `https://你的域名/canvas/` 验证访问，再将 Sub2API 自定义菜单地址改为完整的 `https://你的域名/canvas/`。
5. 在画布渠道设置中填写 `https://你的域名` 和 Sub2API 用户 API Key。验证域名访问正常后，可关闭所选对外端口的公网访问，保留宝塔本机反代。

画布菜单会通过 URL 查询参数传递登录令牌。域名站点应关闭 `/canvas/` 请求日志，或使用不记录查询参数和 Referer 的日志格式。

## 排查

```bash
systemctl status sub2api --no-pager
journalctl -u sub2api -n 80 --no-pager
curl -fsS http://127.0.0.1:8088/health
curl -I http://127.0.0.1:8088/canvas/
```
