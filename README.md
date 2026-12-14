# UPSELF · 独自成长部署包

本目录使用 Docker Compose 编排 PostgreSQL、Redis、Java 核心服务、Go 网关和 Nginx。默认配置面向 Docker Desktop 与 Linux 主机，数据写入项目下的 `data/`。

## 快速开始

```bash
./install.sh
# 无交互部署
./install.sh -y
# 指定访问地址并跳过主机 cron
./install.sh -y --host-ip 192.168.1.20 --skip-cron
```

脚本会加载 `base_support/` 和 `server_support/` 中的镜像归档。若本地缺少应用镜像，且相邻目录 `../upself-server/scripts/build-images.sh` 存在，会调用它构建镜像。应用镜像就绪后，全新克隆可直接执行 `docker-compose up -d`，通过本机回环地址或局域网 IP 访问 HTTP。安装脚本使用选定的主机 IP 生成由 Git 忽略的 `nginx/conf/upself-ssl.conf`，启用 HTTPS。

## 在线与离线

安装支持 Bash、Docker Engine 或 macOS Docker Desktop、Compose V2（可用 `docker compose` 替代 `docker-compose`）。先运行 `docker info` 和 `docker compose config -q`。Linux 如有权限，安装脚本会执行 `setenforce 0`，临时将整机 SELinux 调为宽容模式。需要保持强制模式时请用直接编排方式，并在主机上预先配置挂载权限。

```bash
# 从有权限的镜像仓库拉取全部五个镜像
docker compose pull
./install.sh -y
# 或使用同级完整源码，当前构建脚本固定生成 1.0.0
./install.sh --build-from-source --skip-cron
# 直接编排，首次使用 HTTP，无需证书，不注册备份
docker-compose up -d
docker-compose ps
docker-compose logs --tail=100 upself-core-java
```

在与目标机同架构的联网机器执行 `./sh/package_offline.sh`。有同级构建脚本时自动构建三个应用镜像，否则使用已有镜像或拉取。脚本另导出 PostgreSQL、Redis 和 OpenSSL。复制完整部署目录（包括 `.env`、`server_support/*.tar.gz` 和 `base_support/*.tar.gz`），排除数据、密钥和日志。归档被 Git 忽略，需单独传输。断网主机运行 `./install.sh -y --host-ip 192.168.1.20`。缺少镜像时可能触发在线构建或拉取，请先核对六个归档和标签。

## 访问与默认配置

- 用户门户 `http://HOST_IP:80/`
- 管理员令牌控制台 `http://HOST_IP:80/admin.html`
- Go 网关健康检查 `http://HOST_IP:8080/healthz`
- Java 调试端口 `CORE_JAVA_PORT=18081` 默认映射为 `127.0.0.1:18081 -> 8081`，仅限本机访问 `http://127.0.0.1:18081/api/v1/core/health`。外部请求请通过 Go 网关访问。旧 `.env` 中的 `8081` 若被其他容器占用，安装脚本会在确认 `18081` 可用后自动迁移。直接运行 Compose 前需手动更新旧配置。
- PostgreSQL `5432`，Redis `6379`，安装后 HTTPS `443`。端口、时区、镜像版本和专用数据目录在 `.env` 配置，使用不带引号的 `KEY=value`。定时任务也读取此文件。
- 部署前用防火墙隔离 5432、6379 和 8080，特别是未设置密码的 Redis。可在 `.env` 设置 `REDIS_PORT=127.0.0.1:6379` 等限制绑定。
- 首次初始化前替换 `env/postgres.env` 与 `env/core-java.env` 的相同数据库密码。已有数据库需另外修改数据库角色密码。
- 直接运行 `docker-compose up -d` 时，管理员密钥 `UPSELF_ADMIN_KEY` 默认为 `upself_admin_2026`。访问 `/api/v1/admin/*` 时通过 `X-Admin-Key` 请求头传入。安装脚本会补全缺失或留空的密钥，保留已配置的值，完成时不会打印自定义密钥。
- `admin.html` 和应用内的 `🛡️ 管理后台` 都可通过页面内的鉴权栏填写 `X-Admin-Key`。管理员请求返回 `401` 时，按提示重新输入密钥即可重试。
- 门户通过 `GET /api/v1/weather?city=auto` 按访问者 IP 自动定位城市并获取 Open-Meteo 实时天气，也可手动切换城市。点击 `↻` 会尝试浏览器 GPS 定位，无法获取实时结果时回退到 IP 定位。
- 默认密钥已公开。对外开放前，在 `env/gateway-go.env` 和 `env/core-java.env` 中设置相同的随机密钥，然后运行 `docker compose up -d` 使配置生效。不要提交真实密钥。
- `postgres/db/` 仅在空数据库目录按文件名顺序运行。已有实例升级需单独迁移。示例订阅码均未兑换，投产前移除或替换。

| 订阅 | 示例码 |
| --- | --- |
| 永久 PRO | `UP-LONG-PERM-PRO888` |
| 365 天 PRO | `UP-LONG-365D-K9M24X` |
| 30 天 VIP | `UP-TMP-30D-V7P31A` |
| 7 天 VIP | `UP-TMP-7D-T5R19B` |

## 运维

`./sh/backup_db.sh` 将 PostgreSQL 备份写入 `DATA_ROOT/backup`，默认保留 7 天，可在 `.env` 设置 `DAYS_TO_KEEP`。安装成功后每天 0 点和 12 点运行用户级 cron，可用 `--skip-cron` 跳过。用 `crontab -l` 核对。定期复制备份到异机。恢复前停止写入并保留现场快照，下列命令会覆盖库中的同名对象。

```bash
docker compose stop upself-gateway-go upself-core-java
gzip -dc data/backup/替换为备份文件名.sql.gz | docker exec -i upself-postgres psql -v ON_ERROR_STOP=1 -U upself -d upself
docker compose up -d
```

同级 `upself-server` 源码变更后，用 `./sh/update_server.sh all --build` 构建应用镜像并重建 Java 核心服务、Go 网关和 Nginx。也可用 `./sh/update_server.sh gateway-go --build` 或 `./sh/update_server.sh nginx --build` 只重建指定容器。源码构建使用默认镜像标签 `1.0.0`。使用 `--pull` 可拉取目标服务镜像，省略选项则使用本地镜像。脚本会等待目标服务通过健康检查，单实例切换会短暂中断。

`./uninstall.sh` 交互确认，`./uninstall.sh -y` 保留数据和镜像并移除当前用户的备份任务。请使用安装时的用户和目录。

卸载默认保留数据和镜像。使用 `./uninstall.sh -y --purge-data --rmi` 同时删除项目数据、证书、生成的 HTTPS 配置和 UPSELF 应用镜像。

## 目录

`docker-compose.yml` 是生产编排，`env/` 放服务环境变量，`postgres/db/` 放自动初始化 SQL，`nginx/` 放反向代理与证书，`openssl/` 放自签名证书生成器，`sh/` 放备份、更新和离线打包脚本，`data/` 保存数据库、Redis、日志和备份。

自签名证书仅用于开发和内网环境。公网部署应替换 `nginx/certs/private.crt` 与 `private.key`，并使用真实域名和受信任证书。安装脚本保留已有证书，变更 IP 时请先移走旧证书对再安装。`--purge-data` 同时删除备份和证书，包括手工替换的同名文件。Linux 如遇数据库目录权限问题，请由有相应权限的用户处理。
