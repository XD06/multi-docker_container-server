# TECH_DOC.md

技术文档 | Technical Documentation

## 1. 项目目录结构 | Project Tree
实际仓库：
```plaintext
./
├─ dse最终版.sh          # 主控制台启动脚本，包含安装/扩容、tc 限速、Nginx 反代、配额、监控等全部逻辑
```
运行期（执行后在主机创建）：
```plaintext
/opt/dport-system/
├─ d-console              # 自举后的主控制台
├─ dport                  # CLI 可执行（软链 /usr/local/bin/dport）
├─ docker-compose.yml     # 动态生成的 Compose 文件
├─ state.json             # 容器状态：ip/os/password/bandwidth/original_bandwidth 等
├─ traffic_state.json     # 监控断点续统：archived_rx/tx, last_rx/tx
├─ nginx/
│  ├─ nginx.conf          # Nginx 主配置（含 stream/http）
│  ├─ conf.d/             # 按宿主机端口生成的 stream server 片段
│  └─ http.d/             # 预留 http 片段
└─ quota/
   ├─ quota_config.json   # { global_settings: {quota_limit_speed, quota_enabled, reset_day}, containers: {name: {quota_mb, enabled}} }
   └─ usage_YYYY_MM.json  # { containers: {name: {total_mb, last_update}} }
```

每个目录用途说明：
- `nginx/`：四层反向代理（TCP stream），将宿主端口转发到容器内地址与端口
- `quota/`：配额系统配置与用量数据，供监控与限速逻辑读取
- 根目录文件：`state.json` 为权威状态，`docker-compose.yml` 为编排，`traffic_state.json` 为监控断点

## 2. 逐文件分析 | Per-file Analysis

### 文件路径 | Path: `dse最终版.sh`
- 文件类型 | Language: Bash (POSIX shell with GNU utils)
- 核心职责 | Responsibilities:
  - 首次自举：拷贝为 `/opt/dport-system/d-console`，生成 CLI `/opt/dport-system/dport` 并软链到 `/usr/local/bin/dport`
  - 依赖检查与安装建议：Docker、Docker Compose、jq、bc、iproute2(tc)、ifb 模块
  - 资源估算与推荐配额：基于 CPU 核数、内存、磁盘空间计算最大承载与推荐值
  - 安装/扩容：构建共享基础镜像；生成并启动 `docker-compose.yml`；创建 loopback 卷并挂载进容器 `/root`
  - Nginx(stream) 反代：生成 `<host_port>.conf`，并在容器 `dport-nginx-proxy` 内热重载
  - 主机侧带宽控制：通过 veth + ifb + htb 对上传/下载分向限速；记录并恢复限速；清理残留
  - 监控：结合 `docker stats` 与容器内 `/proc` 信息，展示 CPU/内存/磁盘 I/O/Top 进程/网络速率与累计流量
  - 配额系统：月度配额（GB）、用量累计（MB）、超额自动限速、重置与回滚原始限速
  - 升级/重装/卸载：清理 Nginx 映射、tc 规则、卷与 fstab 条目、镜像与网络

- 依赖关系 | Dependencies:
  - 导入(外部命令)：`docker`, `docker compose|docker-compose`, `jq`, `bc`, `tc`(来自 `iproute2`), `ip`, `modprobe`, `lsmod`, `awk/sed/grep/cut/tr`, `df`, `mount`, `umount`, `systemctl`
  - 导出(产物/接口)：
    - CLI: 安装 `dport` 命令，公开子命令 `add/remove/list/status/shell/monitor/menu`
    - 文件：`docker-compose.yml`, `state.json`, `traffic_state.json`, `nginx/*`, `quota/*`
  - 调用(内部)：见下方主要函数与调用关系

- 主要函数/模块 | Key Functions/Modules
```bash
# 函数: detect_os_family
# 功能: 识别 OS 家族（Debian or RHEL-like），用于给出安装 Compose 插件的建议
# 参数: 无
# 返回: 通过全局变量 OS_FAMILY 传递

# 函数: check_dependencies
# 功能: 检测 docker、compose、jq、bc、tc；尝试加载 ifb 模块；打印指引
# 参数: 无
# 返回: 失败则退出脚本

# 函数: calculate_resources
# 功能: 计算可用 CPU/内存/磁盘，给出推荐配额；交互选择或自定义；计算可承载容器数
# 参数: 无（结果写入全局 OS_CPU/OS_MEM/OS_DISK/MAX_CONTAINERS）
# 逻辑: 以主机总量-预留量为可用资源，按最小单元(0.1 CPU/64MB/256MB)估算最大承载；
#       推荐值随内存/磁盘与核心数变化；用户可自定义

# 函数: install_or_add_manager(mode)
# 功能: 安装或扩容；构建共享镜像；生成 compose；创建卷；启动；设置 root 密码；应用限速
# 参数: mode ∈ {install, add}
# 返回: 失败时返回非零

# 函数: setup_host_bandwidth_control(name, dl_kbs, ul_kbs)
# 功能: 以主机 tc 对容器 veth 出口(上传)与 IFB 出口(下载)限速；保存/恢复原始/当前限速
# 参数: 容器名, 下载KB/s, 上传KB/s（0=不限）
# 逻辑: 容器内取 ifindex -> 主机侧定位 veth；为容器分配唯一 ifbX；清理旧 qdisc；
#       veth root htb 限上传；veth ingress -> mirror redirect 到 ifbX，ifb root htb 限下载

# 函数: cleanup_host_bandwidth_control(name)
# 功能: 清理 veth root/ingress 与 ifb root qdisc，并删除 ifb 设备

# 函数: apply_all_saved_limits
# 功能: 启动时为仍在运行的容器恢复 state.json 中的限速

# 函数: monitor_single_container(name)
# 功能: 集成 docker stats + 容器内 /proc + 自有速率/累计计算；展示配额与限速状态
# 逻辑: 以基线文件与断点状态组合实现“断线续统”；支持 Ctrl+C 安全落盘

# 函数: manage_container_quota(name)
# 功能: 交互式设置/启用/禁用/重置配额；与带宽控制联动（超额限速/回滚原始限速）

# 函数: uninstall_system(mode, context)
# 功能: 完整清理 compose/镜像/网络/卷/fstab/工作目录与符号链接
```

- 调用关系 | Call Relations (简图)
```mermaid
flowchart TD
  A[入口: dse最终版.sh] --> B{自举?}
  B -- 首次 --> C[复制为 /opt/dport-system/d-console 并安装 dport CLI]
  B -- 已安装 --> D[主菜单]
  D --> E[install_or_add_manager]
  E --> F[calculate_resources]
  E --> G[构建共享镜像]
  E --> H[生成 docker-compose.yml]
  E --> I[创建 loopback 卷并挂载]
  E --> J[启动 compose]
  E --> K[为容器设密码]
  E --> L[setup_host_bandwidth_control]
  D --> M[manage_system -> manage_single_container]
  M --> N[monitor_single_container]
  M --> L
  M --> O[manage_container_quota]
  D --> P[uninstall_system]
  subgraph Host Networking
    L --> L1[veth qdisc htb]
    L --> L2[ingress -> ifbX -> htb]
  end
  subgraph Proxy
    E --> Q[nginx.conf + conf.d/*.conf]
    Q --> R[dport-nginx-proxy reload]
  end
```

## 3. 核心交互图 | Core Interaction
```mermaid
sequenceDiagram
  participant U as User
  participant C as d-console / dport (CLI)
  participant DC as Docker/Compose
  participant N as Nginx(stream)
  participant T as Linux tc/ifb
  participant S as state.json/quota/*

  U->>C: 选择安装/扩容/管理/卸载
  C->>DC: 构建镜像/启动容器 (compose up)
  C->>N: 生成并热重载 stream conf (端口映射)
  C->>T: 应用/清理 veth/ifb 限速
  C->>S: 读写 state/quota 以及监控断点
  U->>C: dport add/remove/shell/monitor
  C->>N: reload 配置
  C->>T: 更新限速（含配额超额联动）
```

## 4. 技术说明 | Technical Notes
- 栈 | Stack: Bash, Docker/Compose, Nginx(stream), Linux Traffic Control (tc/htb/ifb), jq
- 设计模式 | Design:
  - 单文件自举：首次运行复制自身，保证后续稳定路径与 CLI 安装
  - 共享基础镜像：同一 OS 镜像多容器复用，减少构建时间与镜像体积
  - 主机侧 QoS：以 tc 控制容器 veth/ifb，避免容器内工具失效与逃逸
  - 状态文件驱动：`state.json` 作为单一事实来源；监控断点/基线文件实现鲁棒统计
- 关键决策 | Decisions:
  - 选择 Nginx stream 而非 iptables DNAT：更易热更新与观测，避免复杂 nat 规则残留
  - 下载限速通过 ifb 镜像重定向：将 ingress 转 egress 以便 htb 生效
  - 持久卷采用 loopback ext4：便于配额与迁移，同时通过 fstab 确保重启后挂载
- 算法/公式 | Algorithms:
  - 资源估算：
    - 可用内存 = 总内存 - 预留(512MB)
    - 可用磁盘 = 可用磁盘 - 预留(5GB)
    - 可用 CPU ≈ 总核数 - 预留(0.5)，且下限 0.5
    - 最大承载 = min(可用内存/64, 可用磁盘/256, 可用CPU/0.1)
    - 推荐配额随主机规格分段计算（详见 `calculate_resources`）

## 5. 待办事项 | TODOs
- 未检测到 `TODO`/`FIXME` 标记；存在注释 `[NEW]/[FIX]` 说明变更点，无未完成事项。 

## 6. 依赖与版本 | Dependencies & Versions
- 必需：Docker, Docker Compose, jq, bc, iproute2(tc), ifb 模块
- 版本获取：
```bash
docker --version
docker compose version || docker-compose --version
jq --version
bc --version
tc -V
```

## 7. 使用代码片段 | Code-like Examples (Bash)
```bash
# 添加端口映射（宿主 10001 -> 容器:22）
dport add 10001 dport-os-1
# 实时监控
dport monitor dport-os-1
# 进入容器
dport shell dport-os-1
# 查看系统状态
dport status
``` 