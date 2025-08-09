# 安装指南 | Installation Guide

## 🔧 系统要求 | System Requirements

### 最低配置
- **操作系统**：Linux (Ubuntu 18.04+, Debian 9+, CentOS 7+, AlmaLinux 8+)
- **权限**：Root 权限或 sudo 访问权限
- **内存**：至少 2GB RAM（推荐 4GB+）
- **存储**：至少 10GB 可用磁盘空间
- **网络**：互联网连接（用于下载依赖）

### 推荐配置
- **CPU**：2 核心以上
- **内存**：4GB+ RAM
- **存储**：20GB+ SSD
- **网络**：稳定的网络连接

## 📋 依赖检查 | Prerequisites

脚本会自动检查以下依赖，如果缺失会给出安装建议：

### 必需依赖
- **Docker**：容器运行时
- **Docker Compose**：容器编排工具
- **jq**：JSON 处理工具
- **bc**：数学计算工具
- **iproute2**：网络管理工具包（提供 tc 命令）
- **ifb 内核模块**：用于下载限速

### 可选依赖
- **firewalld** 或 **ufw**：防火墙管理（用于端口放行提示）

## 🚀 快速安装 | Quick Installation

### 方法 1：直接下载运行（推荐）
```bash
# 下载脚本
wget https://github.com/XD06/multi-docker_container-server/raw/main/dse最终版.sh

# 赋权并运行
chmod +x dse最终版.sh
sudo ./dse最终版.sh
```

### 方法 2：克隆仓库
```bash
# 克隆仓库
git clone https://github.com/XD06/multi-docker_container-server.git
cd multi-docker_container-server

# 运行安装脚本
sudo ./dse最终版.sh
```

## 📝 详细安装步骤 | Detailed Installation Steps

### 步骤 1：依赖安装
如果系统缺少 Docker，脚本会提示安装。您可以手动执行：

**Ubuntu/Debian 系统：**
```bash
# 安装 Docker
curl -fsSL https://get.docker.com -o get-docker.sh
sudo sh get-docker.sh

# 安装 Docker Compose 插件
sudo apt-get update
sudo apt-get install -y docker-compose-plugin

# 安装其他依赖
sudo apt-get install -y jq bc iproute2
```

**CentOS/RHEL/AlmaLinux 系统：**
```bash
# 安装 Docker
curl -fsSL https://get.docker.com -o get-docker.sh
sudo sh get-docker.sh

# 安装 Docker Compose 插件
sudo yum install -y docker-compose-plugin

# 安装其他依赖
sudo yum install -y epel-release
sudo yum install -y jq bc iproute
```

### 步骤 2：启动 Docker 服务
```bash
sudo systemctl enable docker
sudo systemctl start docker

# 验证 Docker 安装
sudo docker --version
sudo docker compose version
```

### 步骤 3：运行安装脚本
```bash
sudo ./dse最终版.sh
```

### 步骤 4：首次配置向导
脚本会引导您完成以下配置：

1. **资源规划**：
   - 系统会自动评估服务器资源
   - 推荐每容器的 CPU、内存、磁盘配额
   - 您可以接受推荐值或自定义

2. **容器配置**：
   - 选择要创建的容器数量
   - 选择操作系统（Ubuntu/Debian/Alpine/AlmaLinux）
   - 可选：设置网络带宽限制

3. **自动部署**：
   - 构建共享基础镜像
   - 创建并启动容器
   - 配置 Nginx 代理
   - 设置容器密码

## 🎯 安装后验证 | Post-Installation Verification

### 检查系统状态
```bash
# 查看系统状态
dport status

# 查看 Docker 容器
sudo docker ps

# 检查网络
sudo docker network ls | grep dport
```

### 测试端口映射
```bash
# 添加端口映射
dport add 10001 dport-os-1

# 检查映射
dport list

# 测试 SSH 连接
ssh root@localhost -p 10001
```

### 检查资源监控
```bash
# 实时监控容器
dport monitor dport-os-1
```

## 🔧 自定义安装选项 | Custom Installation Options

### 修改默认路径
如需修改默认安装路径，编辑脚本中的变量：
```bash
# 编辑脚本
nano dse最终版.sh

# 修改以下变量
WORKDIR="/opt/dport-system"          # 工作目录
VOL_BASE_DIR="/var/lib/dport-volumes" # 数据卷目录
DPORT_SYMLINK="/usr/local/bin/dport"  # CLI 链接位置
```

### 预设资源配额
可以在脚本中预设资源配额，跳过交互式配置：
```bash
# 在 calculate_resources 函数中设置
OS_CPU="0.5"    # CPU 核心数
OS_MEM="512"    # 内存 MB
OS_DISK="2048"  # 磁盘 MB
```

## 🚨 故障排除 | Troubleshooting

### 常见问题及解决方案

**Q1: "Docker 未找到" 错误**
```bash
# 检查 Docker 是否安装
which docker
docker --version

# 如果未安装，按上述步骤安装 Docker
```

**Q2: "权限不足" 错误**
```bash
# 确保使用 root 权限运行
sudo ./dse最终版.sh

# 或者添加用户到 docker 组
sudo usermod -aG docker $USER
# 重新登录后生效
```

**Q3: "端口已被占用" 错误**
```bash
# 检查端口占用
sudo netstat -tlnp | grep :端口号
sudo ss -tlnp | grep :端口号

# 选择其他端口或停止占用进程
```

**Q4: "ifb 模块加载失败"**
```bash
# 手动加载 ifb 模块
sudo modprobe ifb

# 检查模块是否加载
lsmod | grep ifb

# 如果仍然失败，下载限速功能将不可用，但其他功能正常
```

**Q5: "磁盘空间不足"**
```bash
# 检查磁盘空间
df -h

# 清理 Docker 缓存
sudo docker system prune -a

# 减少容器数量或磁盘配额
```

**Q6: "网络连接问题"**
```bash
# 检查 Docker 网络
sudo docker network ls

# 重新创建网络
sudo docker network rm dport-system-net
sudo docker compose down
sudo docker compose up -d
```

### 日志查看
```bash
# 查看容器日志
sudo docker logs dport-nginx-proxy
sudo docker logs dport-os-1

# 查看系统日志
journalctl -u docker
dmesg | grep -i error
```

### 完全重装
如果遇到严重问题，可以完全重装：
```bash
# 进入控制台
sudo ./dse最终版.sh

# 选择：卸载或重装系统 -> 彻底卸载系统
# 然后重新运行安装
```

## 📚 下一步 | Next Steps

安装完成后，您可以：
1. 阅读 [README.md](README.md) 了解详细使用方法
2. 查看 [TECH_DOC.md](TECH_DOC.md) 了解技术细节
3. 配置防火墙放行相应端口
4. 为用户分配容器和端口
5. 设置监控和配额管理

## 💡 小贴士 | Tips

- 建议在测试环境先熟悉系统后再部署到生产环境
- 定期备份 `/opt/dport-system/` 目录中的配置文件
- 监控系统资源使用情况，适时调整配额
- 为容器设置合理的网络限制，避免滥用

如有其他问题，请查看项目 [Issues](https://github.com/XD06/multi-docker_container-server/issues) 或提交新的问题。 