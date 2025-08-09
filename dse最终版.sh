#!/bin/bash
# ========================================================================
# 动态端口映射系统 - v34.2-host-tc (Hybrid Capacity Model)
# ========================================================================
# 作者: AI Assistant & User
# 日期: 2025-07-10
# 描述: 生产就绪版。采用主机 tc (Traffic Control) 实现强大、可靠的带宽限制。
#   3. [STABILITY] 继承 v34.1 的所有修复，包括网络性能和流量统计持久化。
#      这是目前最强大、最稳定的版本。
# ========================================================================

# --- 全局变量和颜色定义 --------------------------------------------------
WORKDIR="/opt/dport-system"
VOL_BASE_DIR="/var/lib/dport-volumes"
CONSOLE_SCRIPT="$WORKDIR/d-console"
COMPOSE_FILE="$WORKDIR/docker-compose.yml"
STATE_FILE="$WORKDIR/state.json"
TRAFFIC_STATE_FILE="$WORKDIR/traffic_state.json"
DPORT_CLI_SCRIPT="$WORKDIR/dport"
DPORT_SYMLINK="/usr/local/bin/dport"
PROJECT_NAME="dport-system"

C_RESET='\033[0m';  C_RED='\033[0;31m';   C_GREEN='\033[0;32m'
C_YELLOW='\033[0;33m'; C_BLUE='\033[0;34m';  C_CYAN='\033[0;36m'

COMPOSE_CMD=""
OS_FAMILY=""

# --- 脚本自举 (Bootstrapping) --------------------------------------------
if [ "$(realpath "$0")" != "$CONSOLE_SCRIPT" ]; then
    echo -e "${C_GREEN}正在进行首次初始化，部署核心控制组件...${C_RESET}"
    mkdir -p "$WORKDIR"
    cp "$0" "$CONSOLE_SCRIPT"
    chmod +x "$CONSOLE_SCRIPT"
    echo -e " - 主控制台已部署到 ${C_YELLOW}$CONSOLE_SCRIPT${C_RESET}"

    cat > "$DPORT_CLI_SCRIPT" <<'EOF'
#!/bin/bash
WORKDIR="/opt/dport-system"
STATE_FILE="$WORKDIR/state.json"
CONF_DIR="$WORKDIR/nginx/conf.d"
COMPOSE_FILE="$WORKDIR/docker-compose.yml"
CONSOLE_SCRIPT="$WORKDIR/d-console"

if docker compose version &>/dev/null; then COMPOSE_CMD="docker compose"; elif docker-compose version &>/dev/null; then COMPOSE_CMD="docker-compose"; else COMPOSE_CMD=""; fi
cd "$WORKDIR" 2>/dev/null || { echo "Error: Working directory $WORKDIR not found."; exit 1; }

C_RESET='\033[0m'; C_GREEN='\033[0;32m'; C_YELLOW='\033[0;33m'; C_CYAN='\033[0;36m'; C_RED='\033[0;31m'

reload_nginx() {
    if ! docker exec dport-nginx-proxy nginx -t >/dev/null 2>&1; then echo -e "${C_RED}❌ Nginx 配置语法错误，操作被拒绝。${C_RESET}"; docker exec dport-nginx-proxy nginx -t; return 1; fi
    if ! docker exec dport-nginx-proxy nginx -s reload >/dev/null 2>&1; then echo -e "${C_RED}❌ Nginx 重载失败。${C_RESET}"; return 1; fi
    return 0
}

list_mappings() {
    echo "--- 当前端口映射 ---"
    if [ ! -f "$STATE_FILE" ]; then echo " (系统尚未安装)"; return; fi
    if [ ! -d "$CONF_DIR" ] || [ -z "$(ls -A "$CONF_DIR"/*.conf 2>/dev/null)" ]; then echo " (无)"; else
        grep -rh "listen" "$CONF_DIR" | sed -E 's/.*listen ([0-9]+);.*proxy_pass ([^;]+);.*/\1 -> \2/' | while read -r line; do
            ip_port=$(echo "$line" | awk '{print $3}'); ip=$(echo "$ip_port" | cut -d: -f1)
            data=$(jq -r --arg ip "$ip" '.containers[] | select(. != null and .ip == $ip) | .name + " (" + .os + ")"' "$STATE_FILE")
            if [ -n "$data" ]; then echo "$line" | sed "s/$ip_port/$data:$(echo $ip_port | cut -d: -f2)/"; else echo "$line"; fi
        done
    fi
}

case "$1" in
    add)
        if [ ! -f "$STATE_FILE" ]; then echo -e "${C_RED}❌ 系统尚未安装。${C_RESET}"; exit 1; fi
        HOST_PORT=$2; TARGET_CONTAINER=$3; TARGET_PORT=${4:-22}
        if [ -z "$HOST_PORT" ] || [ -z "$TARGET_CONTAINER" ]; then echo -e "${C_RED}❌ 用法: dport add <宿主机端口> <容器名> [容器内端口]${C_RESET}"; exit 1; fi
        TARGET_IP=$(jq -r --arg name "$TARGET_CONTAINER" '.containers[] | select(.name == $name) | .ip' "$STATE_FILE")
        if [ -z "$TARGET_IP" ]; then echo -e "${C_RED}❌ 错误: 容器 '$TARGET_CONTAINER' 未找到。${C_RESET}"; exit 1; fi
        if ss -tln | grep -q ":$HOST_PORT "; then echo -e "${C_RED}❌ 错误: 端口 $HOST_PORT 已被占用。${C_RESET}"; exit 1; fi
        CONF_FILE="$CONF_DIR/$HOST_PORT.conf"
        echo "server { listen $HOST_PORT; proxy_pass $TARGET_IP:$TARGET_PORT; proxy_timeout 1h; }" > "$CONF_FILE"
        if reload_nginx; then
            echo -e "${C_GREEN}✅ 映射已添加: $HOST_PORT -> $TARGET_CONTAINER:$TARGET_PORT${C_RESET}"
            echo -e "${C_YELLOW}💡 请注意：如果无法访问，请检查您的主机防火墙。${C_RESET}"
            if command -v firewalld &>/dev/null && systemctl is-active --quiet firewalld; then
                echo -e "${C_CYAN}   检测到 firewalld，请运行: sudo firewall-cmd --zone=public --add-port=${HOST_PORT}/tcp --permanent && sudo firewall-cmd --reload${C_RESET}"
            elif command -v ufw &>/dev/null && ufw status | grep -q 'Status: active'; then
                echo -e "${C_CYAN}   检测到 ufw，请运行: sudo ufw allow ${HOST_PORT}/tcp${C_RESET}"
            fi
        else echo -e "${C_RED} > 操作失败，正在回滚...${C_RESET}"; rm -f "$CONF_FILE"; fi
        ;;
    remove)
        if [ ! -f "$STATE_FILE" ]; then echo -e "${C_RED}❌ 系统尚未安装。${C_RESET}"; exit 1; fi
        HOST_PORT=$2; if [ -z "$HOST_PORT" ]; then echo -e "${C_RED}❌ 用法: dport remove <宿主机端口>${C_RESET}"; exit 1; fi
        CONF_FILE="$CONF_DIR/$HOST_PORT.conf"; if [ ! -f "$CONF_FILE" ]; then echo -e "${C_YELLOW}⚠️ 警告: 端口 $HOST_PORT 的映射不存在。${C_RESET}"; exit 1; fi
        rm -f "$CONF_FILE"
        if reload_nginx; then
            echo -e "${C_GREEN}✅ 映射已移除: $HOST_PORT${C_RESET}"; echo -e "${C_YELLOW}💡 提示：如果之前已在防火墙中放行此端口，您可能需要手动将其移除。${C_RESET}"
        else echo -e "${C_RED} > Nginx 重载失败，但配置文件已被移除。${C_RESET}"; fi
        ;;
    list)   list_mappings ;;
    status)
        if [ ! -f "$COMPOSE_FILE" ]; then echo -e "${C_RED}❌ 系统尚未安装。${C_RESET}"; exit 1; fi
        if [ -z "$COMPOSE_CMD" ]; then echo -e "${C_RED}❌ Docker Compose 未找到!${C_RESET}"; exit 1; fi
        echo -e "--- 系统状态 ---"; ${COMPOSE_CMD} ps; list_mappings
        ;;
    shell)
        if [ ! -f "$STATE_FILE" ]; then echo -e "${C_RED}❌ 系统尚未安装。${C_RESET}"; exit 1; fi
        TARGET_CONTAINER=$2
        if [ -z "$TARGET_CONTAINER" ]; then echo -e "${C_RED}❌ 用法: dport shell <容器名>${C_RESET}"; exit 1; fi
        if ! jq -e --arg name "$TARGET_CONTAINER" '.containers[] | select(.name == $name)' "$STATE_FILE" >/dev/null; then
            echo -e "${C_RED}❌ 错误: 容器 '$TARGET_CONTAINER' 未找到。${C_RESET}"; exit 1
        fi
        echo -e "${C_GREEN}🚀 正在进入容器 '${TARGET_CONTAINER}' 的 shell...${C_RESET}"
        echo -e "${C_YELLOW}💡 提示: 输入 'exit' 返回命令行${C_RESET}"
        docker exec -it "$TARGET_CONTAINER" /bin/bash 2>/dev/null || docker exec -it "$TARGET_CONTAINER" /bin/sh
        ;;
    monitor)
        exec "$CONSOLE_SCRIPT" "monitor_direct" "$2"
        ;;
    menu|console) echo -e "🚀 启动交互式控制台..."; exec "$CONSOLE_SCRIPT" ;;
    *)
        echo -e "${C_CYAN}📖 dport CLI v34.2-host-tc${C_RESET}"; echo -e "   一个用于日常操作的快速命令行工具。"
        if [ -f "$STATE_FILE" ] && [ "$(jq '.containers | map(select(.!=null)) | length' "$STATE_FILE")" -gt 0 ]; then
            echo -e "\n${C_GREEN}--- 可用的目标容器 ---${C_RESET}"; jq -r '.containers[] | select(. != null) | " - " + .name + " (" + .os + " | " + .disk_quota + ")" ' "$STATE_FILE"
            EXAMPLE_TARGET=$(jq -r '.containers[] | select(. != null) | .name' "$STATE_FILE" | head -n 1)
        else echo -e "\n ${C_YELLOW}(系统尚未安装或无可用容器。)$C_RESET"; EXAMPLE_TARGET="<container_name>"; fi
        echo -e "\n${C_YELLOW}--- 端口映射命令 ---${C_RESET}"
        echo -e " ${C_GREEN}dport add <宿主机端口> <容器名> [容器内端口]${C_RESET}"; echo -e "   ${C_CYAN}示例: dport add 10001 ${EXAMPLE_TARGET:-<container_name>}${C_RESET}\n"
        echo -e " ${C_GREEN}dport remove <宿主机端口>${C_RESET}"; echo -e "   ${C_CYAN}示例: dport remove 10001${C_RESET}\n"
        echo -e "\n${C_YELLOW}--- 容器管理命令 ---${C_RESET}"
        echo -e " ${C_GREEN}dport shell <容器名>${C_RESET}"; echo -e "   ${C_CYAN}示例: dport shell ${EXAMPLE_TARGET:-<container_name>}${C_RESET}\n"
        echo -e " ${C_GREEN}dport monitor <容器名>${C_RESET}"; echo -e "   ${C_CYAN}示例: dport monitor ${EXAMPLE_TARGET:-<container_name>}${C_RESET}\n"
        echo -e "\n${C_YELLOW}--- 系统命令 ---${C_RESET}"
        echo -e " ${C_GREEN}dport list | status | menu${C_RESET}"
        ;;
esac
EOF
    chmod +x "$DPORT_CLI_SCRIPT"; ln -sf "$DPORT_CLI_SCRIPT" "$DPORT_SYMLINK"
    echo -e " - 命令行工具已部署到 ${C_YELLOW}$DPORT_CLI_SCRIPT${C_RESET}"
    echo -e " - 系统命令已链接到 ${C_YELLOW}$DPORT_SYMLINK${C_RESET}"

    if ! echo "$PATH" | grep -q "/usr/local/bin"; then
        echo -e "\n${C_YELLOW}⚠️ 警告: /usr/local/bin 不在您的 PATH 环境变量中。${C_RESET}"
        echo -e "   您可能无法直接运行 'dport' 命令。请尝试以下操作之一："
        echo -e "   1. 重新登录您的 shell 会话。"
        echo -e "   2. 运行 'source ~/.bashrc' 或 'source ~/.zshrc'。 "
        echo -e "   3. 始终使用完整路径: ${C_CYAN}/opt/dport-system/dport${C_RESET}"
    fi

    echo -e "\n${C_GREEN}✅ 初始化完成！正在启动控制台...${C_RESET}"; sleep 2
    exec "$CONSOLE_SCRIPT" "$@"
fi

# ========================================================================
# --- 函数定义区 (All functions are defined here before execution) ---
# ========================================================================

print_header() { echo -e "\n${C_CYAN}========================================================\n $1 \n========================================================${C_RESET}"; }

detect_os_family() {
    if [ -f /etc/os-release ]; then . /etc/os-release;
        if [[ "$ID" == "debian" || "$ID_LIKE" == "debian" ]]; then OS_FAMILY="debian";
        elif [[ "$ID" == "centos" || "$ID" == "rhel" || "$ID" == "fedora" || "$ID_LIKE" == *"rhel"* ]]; then OS_FAMILY="rhel"; fi
    fi
}

install_package() {
    local pkg_name=$1
    local real_pkg_name=$1
    # iproute2 provides 'tc'
    if [ "$pkg_name" == "tc" ]; then real_pkg_name="iproute2"; fi

    if ! command -v "$pkg_name" &>/dev/null; then
        echo -e "${C_YELLOW} > 正在安装依赖 '$real_pkg_name' (for '$pkg_name')...${C_RESET}"
        if [ "$OS_FAMILY" == "debian" ]; then apt-get update -y >/dev/null 2>&1 && apt-get install -y "$real_pkg_name" >/dev/null 2>&1
        elif [ "$OS_FAMILY" == "rhel" ]; then if [ "$real_pkg_name" == "jq" ]; then yum install -y epel-release >/dev/null 2>&1; fi; yum install -y "$real_pkg_name" >/dev/null 2>&1
        else echo -e "${C_RED}❌ 不支持的操作系统家族。请手动安装 '$real_pkg_name'。${C_RESET}"; return 1; fi
        if ! command -v "$pkg_name" &>/dev/null; then echo -e "${C_RED}❌ 无法安装 '$real_pkg_name'。${C_RESET}"; return 1; fi
    fi; return 0
}

check_dependencies() {
    print_header "正在检查系统环境依赖"
    if ! command -v docker &> /dev/null; then echo -e "${C_RED}❌ 错误: 未找到 Docker。${C_RESET}\n请先安装 Docker。您可以尝试运行:\n${C_YELLOW}   curl -fsSL https://get.docker.com -o get-docker.sh && sh get-docker.sh${C_RESET}"; exit 1; fi
    echo -e "${C_GREEN}✅ Docker 已安装。${C_RESET}"

    if docker compose version &>/dev/null; then COMPOSE_CMD="docker compose"; echo -e "${C_GREEN}✅ Docker Compose v2 (plugin) 已找到。${C_RESET}";
    elif docker-compose version &>/dev/null; then COMPOSE_CMD="docker-compose"; echo -e "${C_GREEN}✅ Docker Compose v1 (standalone) 已找到。${C_RESET}";
    else echo -e "${C_RED}❌ 错误: 未找到 Docker Compose。${C_RESET}\n请安装 Docker Compose。根据您的系统, 推荐运行:";
        if [ "$OS_FAMILY" == "debian" ]; then echo -e "${C_YELLOW}   sudo apt-get update && sudo apt-get install -y docker-compose-plugin${C_RESET}";
        elif [ "$OS_FAMILY" == "rhel" ]; then echo -e "${C_YELLOW}   sudo yum install -y docker-compose-plugin${C_RESET}"; fi; exit 1; fi
    install_package "jq" || exit 1
    install_package "bc" || exit 1
    install_package "tc" || exit 1
    
    # [NEW] 检查并加载 ifb 内核模块
    if ! lsmod | grep -q "ifb"; then
        echo -e "${C_YELLOW} > 正在加载 'ifb' 内核模块用于下载限速...${C_RESET}"
        modprobe ifb
        if ! lsmod | grep -q "ifb"; then
            echo -e "${C_RED}❌ 错误: 无法加载 'ifb' 内核模块。下载限速功能将不可用。${C_RESET}"
        else
            echo -e "${C_GREEN}✅ 'ifb' 模块已加载。${C_RESET}"
        fi
    else
        echo -e "${C_GREEN}✅ 'ifb' 模块已加载。${C_RESET}"
    fi
    echo "--------------------------------------------------------"
}

create_loop_volume() {
    local container_name=$1; local size_mb=$2; local vol_dir="${VOL_BASE_DIR}/${container_name}"; local img_file="${VOL_BASE_DIR}/${container_name}.img"
    echo -e "  > 正在为 ${container_name} 创建 ${size_mb}MB 的独立存储卷..."
    if mountpoint -q "${vol_dir}"; then echo -e "${C_YELLOW}  > 警告: '${vol_dir}' 已被挂载, 跳过创建。${C_RESET}"; return 0; fi
    rm -rf "${vol_dir}"; mkdir -p "${vol_dir}"
    if [ ! -f "$img_file" ]; then
        echo -e "    - 创建虚拟磁盘文件: ${img_file}"; fallocate -l "${size_mb}M" "$img_file" >/dev/null 2>&1 || dd if=/dev/zero of="$img_file" bs=1M count="$size_mb" >/dev/null 2>&1
        echo -e "    - 格式化为 ext4 文件系统..."; mkfs.ext4 -F "$img_file" >/dev/null 2>&1
    fi
    echo -e "    - 挂载存储卷到 ${vol_dir}"; if ! mount -o loop "$img_file" "$vol_dir"; then echo -e "${C_RED}❌ 错误: 挂载虚拟磁盘失败。${C_RESET}"; rm -rf "$vol_dir" "$img_file"; return 1; fi
    if ! grep -qF "$img_file" /etc/fstab; then echo "$img_file $vol_dir ext4 loop,defaults 0 0" >> /etc/fstab;
        if command -v systemctl &>/dev/null; then echo -e "    - 正在重载 systemd 配置以识别 fstab 变更..."; systemctl daemon-reload; fi;
    fi
    echo -e "${C_GREEN}  > 存储卷创建并挂载成功。${C_RESET}"; return 0
}

generate_unique_password() { head /dev/urandom | tr -dc A-Za-z0-9 | head -c 12; }

generate_progress_bar() {
    local percentage=$1; local bar_length=${2:-30}
    local filled=$(awk "BEGIN {printf \"%.0f\", $percentage * $bar_length / 100}")
    local empty=$((bar_length - filled))
    local bar=""; local color=""
    if (( $(echo "$percentage >= 90" | bc -l 2>/dev/null || echo "0") )); then color="${C_RED}";
    elif (( $(echo "$percentage >= 70" | bc -l 2>/dev/null || echo "0") )); then color="${C_YELLOW}";
    else color="${C_GREEN}"; fi
    for ((i=0; i<filled; i++)); do bar+="█"; done
    for ((i=0; i<empty; i++)); do bar+="░"; done
    echo "${color}${bar}${C_RESET}"
}

QUOTA_DATA_DIR="/opt/dport-system/quota"
QUOTA_CONFIG_FILE="$QUOTA_DATA_DIR/quota_config.json"
QUOTA_USAGE_FILE="$QUOTA_DATA_DIR/usage_$(date +%Y_%m).json"
init_quota_system() { mkdir -p "$QUOTA_DATA_DIR"; if [ ! -f "$QUOTA_CONFIG_FILE" ]; then cat > "$QUOTA_CONFIG_FILE" <<'EOF'
{"global_settings": {"quota_limit_speed": 1024, "quota_enabled": true, "reset_day": 1}, "containers": {}}
EOF
fi; if [ ! -f "$QUOTA_USAGE_FILE" ]; then echo '{"containers": {}}' > "$QUOTA_USAGE_FILE"; fi; }
set_container_quota() { local container_name="$1"; local quota_gb="$2"; init_quota_system; local quota_mb=$(awk "BEGIN {printf \"%.0f\", $quota_gb * 1024}"); jq --arg name "$container_name" --arg quota "$quota_mb" '.containers[$name] = {"quota_mb": ($quota | tonumber), "enabled": true}' "$QUOTA_CONFIG_FILE" > "${QUOTA_CONFIG_FILE}.tmp" && mv "${QUOTA_CONFIG_FILE}.tmp" "$QUOTA_CONFIG_FILE"; echo "已为容器 '$container_name' 设置月度流量配额: ${quota_gb} GB"; }
get_container_quota() { if [ ! -f "$QUOTA_CONFIG_FILE" ]; then echo "0"; return; fi; echo "$(jq -r --arg name "$1" '.containers[$name].quota_mb // 0' "$QUOTA_CONFIG_FILE")"; }
is_quota_enabled() { if [ ! -f "$QUOTA_CONFIG_FILE" ]; then echo "false"; return; fi; local global_enabled=$(jq -r '.global_settings.quota_enabled // false' "$QUOTA_CONFIG_FILE"); local container_enabled=$(jq -r --arg name "$1" '.containers[$name].enabled // false' "$QUOTA_CONFIG_FILE"); if [ "$global_enabled" = "true" ] && [ "$container_enabled" = "true" ]; then echo "true"; else echo "false"; fi; }
record_traffic_usage() { local container_name="$1"; local total_mb="$2"; init_quota_system; jq --arg name "$container_name" --arg total "$total_mb" '.containers[$name] = {"total_mb": ($total | tonumber), "last_update": now}' "$QUOTA_USAGE_FILE" > "${QUOTA_USAGE_FILE}.tmp" && mv "${QUOTA_USAGE_FILE}.tmp" "$QUOTA_USAGE_FILE"; }
get_monthly_usage() { if [ ! -f "$QUOTA_USAGE_FILE" ]; then echo "0"; return; fi; echo "$(jq -r --arg name "$1" '.containers[$name].total_mb // 0' "$QUOTA_USAGE_FILE")"; }
check_quota_exceeded() { if [ "$(is_quota_enabled "$1")" != "true" ]; then echo "false"; return; fi; local quota_mb=$(get_container_quota "$1"); local usage_mb=$(get_monthly_usage "$1"); if [ "$quota_mb" -gt 0 ] && (( $(echo "$usage_mb >= $quota_mb" | bc -l 2>/dev/null || echo "0") )); then echo "true"; else echo "false"; fi; }
get_quota_limit_speed() { if [ ! -f "$QUOTA_CONFIG_FILE" ]; then echo "1024"; return; fi; echo "$(jq -r '.global_settings.quota_limit_speed // 1024' "$QUOTA_CONFIG_FILE")"; }
set_quota_limit_speed() { init_quota_system; jq --arg speed "$1" '.global_settings.quota_limit_speed = ($speed | tonumber)' "$QUOTA_CONFIG_FILE" > "${QUOTA_CONFIG_FILE}.tmp" && mv "${QUOTA_CONFIG_FILE}.tmp" "$QUOTA_CONFIG_FILE"; echo "已设置配额超额限速: $1 KB/s"; }
apply_quota_limit() { 
    local container_name="$1"
    local total_traffic_mb="$2"  # 传入实时总流量数据
    
    if [ "$(is_quota_enabled "$container_name")" != "true" ]; then
        return 0
    fi
    
    local quota_mb=$(get_container_quota "$container_name")
    if [ "$quota_mb" -le 0 ]; then
        return 0
    fi
    
    # 使用传入的实时流量数据检查是否超额
    if (( $(echo "$total_traffic_mb >= $quota_mb" | bc -l 2>/dev/null || echo "0") )); then
        local limit_speed=$(get_quota_limit_speed)
        echo -e "  配额状态: ${C_RED}已超额 - 限速 ${limit_speed} KB/s${C_RESET}"
        
        # 检查当前是否已经是配额限速，避免重复设置
        local current_dl=$(jq -r --arg name "$container_name" '.containers[] | select(.name == $name) | .download_limit // 0' "$STATE_FILE")
        local current_ul=$(jq -r --arg name "$container_name" '.containers[] | select(.name == $name) | .upload_limit // 0' "$STATE_FILE")
        
        if [ "$current_dl" != "$limit_speed" ] || [ "$current_ul" != "$limit_speed" ]; then
            echo "容器 '$container_name' 已超过月度流量配额，应用限速: ${limit_speed} KB/s"
            setup_host_bandwidth_control "$container_name" "$limit_speed" "$limit_speed"
        fi
    else
        # 如果没有超额，检查是否需要恢复原始带宽限制
        local current_dl=$(jq -r --arg name "$container_name" '.containers[] | select(.name == $name) | .download_limit // 0' "$STATE_FILE")
        local current_ul=$(jq -r --arg name "$container_name" '.containers[] | select(.name == $name) | .upload_limit // 0' "$STATE_FILE")
        local limit_speed=$(get_quota_limit_speed)
        
        # 如果当前限制是配额限速，但现在没有超额，则恢复原始限制
        if [ "$current_dl" = "$limit_speed" ] && [ "$current_ul" = "$limit_speed" ]; then
            local original_dl=$(jq -r --arg name "$container_name" '.containers[] | select(.name == $name) | .original_download_limit // 0' "$STATE_FILE")
            local original_ul=$(jq -r --arg name "$container_name" '.containers[] | select(.name == $name) | .original_upload_limit // 0' "$STATE_FILE")
            echo "配额未超额，恢复原始带宽限制..."
            setup_host_bandwidth_control "$container_name" "$original_dl" "$original_ul"
        fi
    fi
}

# [NEW] Host-based Bandwidth Control using `tc`
setup_host_bandwidth_control() {
    local container_name="$1"
    local download_kbs="$2"  # KB/s
    local upload_kbs="$3"    # KB/s

    # 1. --- 验证和发现接口 ---
    if ! docker ps -q --filter "name=^${container_name}$" | grep -q .; then
        echo -e "${C_RED}❌ 容器 '${container_name}' 未运行，无法设置带宽。${C_RESET}"
        return 1
    fi

    # 发现容器在主机上的 veth 接口
    local if_index_in_container
    if_index_in_container=$(docker exec "$container_name" cat /sys/class/net/eth0/ifindex 2>/dev/null)
    if [ -z "$if_index_in_container" ]; then
        echo -e "${C_RED}❌ 无法获取容器 '${container_name}' 的网络接口索引。${C_RESET}"
        return 1
    fi
    local veth_on_host
    veth_on_host=$(ip -o link | grep "^${if_index_in_container}:" | awk -F': ' '{print $2}' | awk -F'@' '{print $1}')
    if [ -z "$veth_on_host" ]; then
        echo -e "${C_RED}❌ 无法找到容器 '${container_name}' 在主机上的 veth 接口。${C_RESET}"
        return 1
    fi

    # 为每个容器创建一个唯一的 ifb 设备
    local container_index=$(jq -r --arg name "$container_name" '.containers | to_entries | .[] | select(.value.name == $name) | .key' "$STATE_FILE")
    if [ -z "$container_index" ]; then echo -e "${C_RED}❌ 无法获取容器索引，无法创建IFB设备。${C_RESET}"; return 1; fi
    local ifb_dev="ifb${container_index}"

    # 2. --- 清理旧规则 ---
    # 清理 veth 上的出口和入口规则
    tc qdisc del dev "$veth_on_host" root >/dev/null 2>&1
    tc qdisc del dev "$veth_on_host" ingress >/dev/null 2>&1
    # 清理 ifb 上的出口规则
    tc qdisc del dev "$ifb_dev" root >/dev/null 2>&1
    
    # 3. --- 应用新规则 ---
    # 处理空输入
    download_kbs=${download_kbs:-0}
    upload_kbs=${upload_kbs:-0}
    
    echo -e "${C_GREEN}🌐 正在为容器 '${container_name}' 在主机上设置带宽...${C_RESET}"
    echo -e "   - 目标主机接口: ${C_YELLOW}${veth_on_host}${C_RESET}"

    # --- 上传限制 (Egress on veth) ---
    if [ "$upload_kbs" -gt 0 ]; then
        local upload_kbit=$((upload_kbs * 8))
        echo -e "   - 设置上传限制: ${C_YELLOW}${upload_kbs} KB/s (${upload_kbit} kbit/s)${C_RESET}"
        tc qdisc add dev "$veth_on_host" root handle 1: htb default 10
        tc class add dev "$veth_on_host" parent 1: classid 1:10 htb rate "${upload_kbit}kbit"
    fi

    # --- 下载限制 (Ingress on veth -> Egress on ifb) ---
    if [ "$download_kbs" -gt 0 ]; then
        local download_kbit=$((download_kbs * 8))
        echo -e "   - 设置下载限制: ${C_YELLOW}${download_kbs} KB/s (${download_kbit} kbit/s)${C_RESET}"
        
        # 确保 ifb 设备存在并启动
        if ! ip link show "$ifb_dev" >/dev/null 2>&1; then
            ip link add "$ifb_dev" type ifb
        fi
        ip link set dev "$ifb_dev" up

        # 1. 在 veth 上创建 ingress qdisc
        tc qdisc add dev "$veth_on_host" handle ffff: ingress
        # 2. 将 veth 的所有入口流量重定向到 ifb 设备
        tc filter add dev "$veth_on_host" parent ffff: protocol all u32 match u32 0 0 action mirred egress redirect dev "$ifb_dev"
        # 3. 在 ifb 设备上应用出口限制 (这现在是容器的下载流量)
        tc qdisc add dev "$ifb_dev" root handle 1: htb default 10
        tc class add dev "$ifb_dev" parent 1: classid 1:10 htb rate "${download_kbit}kbit"
    fi
    
    if [ "$upload_kbs" -eq 0 ] && [ "$download_kbs" -eq 0 ]; then
        echo -e "   - ${C_GREEN}清除所有带宽限制。${C_RESET}"
    fi

    # 4. --- 保存状态 ---
    # 检查这是否是用户手动设置的带宽限制（非配额限速）
    local limit_speed=$(get_quota_limit_speed)
    if [ "$download_kbs" != "$limit_speed" ] || [ "$upload_kbs" != "$limit_speed" ]; then
        # 这是用户手动设置的带宽限制，同时更新原始带宽限制
        jq --arg name "$container_name" --argjson dl "$download_kbs" --argjson ul "$upload_kbs" \
           '(.containers[] | select(.name == $name)) |= (. + {"download_limit": $dl, "upload_limit": $ul, "original_download_limit": $dl, "original_upload_limit": $ul})' \
           "$STATE_FILE" > "${STATE_FILE}.tmp" && mv "${STATE_FILE}.tmp" "$STATE_FILE"
    else
        # 这是配额限速，只更新当前限制，不更新原始限制
        jq --arg name "$container_name" --argjson dl "$download_kbs" --argjson ul "$upload_kbs" \
           '(.containers[] | select(.name == $name)) |= (. + {"download_limit": $dl, "upload_limit": $ul})' \
           "$STATE_FILE" > "${STATE_FILE}.tmp" && mv "${STATE_FILE}.tmp" "$STATE_FILE"
    fi
    
    echo -e "${C_GREEN}✅ 主机带宽控制设置完成。${C_RESET}"
    return 0
}

# [NEW] 清理指定容器的带宽控制规则
cleanup_host_bandwidth_control() {
    local container_name="$1"
    
    local if_index_in_container=$(docker exec "$container_name" cat /sys/class/net/eth0/ifindex 2>/dev/null)
    if [ -z "$if_index_in_container" ]; then return; fi
    
    local veth_on_host=$(ip -o link | grep "^${if_index_in_container}:" | awk -F': ' '{print $2}' | awk -F'@' '{print $1}')
    if [ -z "$veth_on_host" ]; then return; fi

    local container_index=$(jq -r --arg name "$container_name" '.containers | to_entries | .[] | select(.value.name == $name) | .key' "$STATE_FILE")
    if [ -z "$container_index" ]; then return; fi
    local ifb_dev="ifb${container_index}"

    echo -e " > 清理容器 '${container_name}' 的主机网络规则 (veth: $veth_on_host, ifb: $ifb_dev)..."
    tc qdisc del dev "$veth_on_host" root >/dev/null 2>&1
    tc qdisc del dev "$veth_on_host" ingress >/dev/null 2>&1
    tc qdisc del dev "$ifb_dev" root >/dev/null 2>&1
    
    if ip link show "$ifb_dev" >/dev/null 2>&1; then
        ip link set dev "$ifb_dev" down
        ip link delete "$ifb_dev" >/dev/null 2>&1
    fi
}

check_system_residue() {
    echo -e "\n${C_CYAN}=== 系统残留检查 ===${C_RESET}"
    
    # 检查 Docker 相关残留
    local docker_images=$(docker images --format "table {{.Repository}}:{{.Tag}}" | grep "$PROJECT_NAME" 2>/dev/null || true)
    if [ -n "$docker_images" ]; then
        echo -e "${C_YELLOW}Docker 镜像残留:${C_RESET}"
        echo "$docker_images" | sed 's/^/  /'
    else
        echo -e "${C_GREEN}✅ 无 Docker 镜像残留${C_RESET}"
    fi
    
    local docker_containers=$(docker ps -a --format "table {{.Names}}" | grep "$PROJECT_NAME" 2>/dev/null || true)
    if [ -n "$docker_containers" ]; then
        echo -e "${C_YELLOW}Docker 容器残留:${C_RESET}"
        echo "$docker_containers" | sed 's/^/  /'
    else
        echo -e "${C_GREEN}✅ 无 Docker 容器残留${C_RESET}"
    fi
    
    local docker_networks=$(docker network ls --format "table {{.Name}}" | grep "$PROJECT_NAME" 2>/dev/null || true)
    if [ -n "$docker_networks" ]; then
        echo -e "${C_YELLOW}Docker 网络残留:${C_RESET}"
        echo "$docker_networks" | sed 's/^/  /'
    else
        echo -e "${C_GREEN}✅ 无 Docker 网络残留${C_RESET}"
    fi
    
    # 检查文件系统残留
    local mount_residue=$(mount | grep "$VOL_BASE_DIR" 2>/dev/null || true)
    if [ -n "$mount_residue" ]; then
        echo -e "${C_YELLOW}挂载点残留:${C_RESET}"
        echo "$mount_residue" | sed 's/^/  /'
    else
        echo -e "${C_GREEN}✅ 无挂载点残留${C_RESET}"
    fi
    
    local fstab_residue=$(grep "$VOL_BASE_DIR" /etc/fstab 2>/dev/null || true)
    if [ -n "$fstab_residue" ]; then
        echo -e "${C_YELLOW}fstab 条目残留:${C_RESET}"
        echo "$fstab_residue" | sed 's/^/  /'
    else
        echo -e "${C_GREEN}✅ 无 fstab 条目残留${C_RESET}"
    fi
    
    if [ -d "$WORKDIR" ]; then
        echo -e "${C_YELLOW}工作目录残留: ${WORKDIR}${C_RESET}"
    else
        echo -e "${C_GREEN}✅ 无工作目录残留${C_RESET}"
    fi
    
    if [ -L "$DPORT_SYMLINK" ] || [ -f "$DPORT_SYMLINK" ]; then
        echo -e "${C_YELLOW}符号链接残留: ${DPORT_SYMLINK}${C_RESET}"
    else
        echo -e "${C_GREEN}✅ 无符号链接残留${C_RESET}"
    fi
    
    echo -e "${C_CYAN}=== 残留检查完成 ===${C_RESET}"
}

# ========================================================================
apply_all_saved_limits() {
    if [ ! -f "$STATE_FILE" ]; then return; fi
    
    print_header "正在恢复已保存的带宽限制"
    
    jq -c '.containers[] | select(. != null and (.download_limit > 0 or .upload_limit > 0))' "$STATE_FILE" | while read -r container_json; do
        local name=$(echo "$container_json" | jq -r '.name')
        local dl=$(echo "$container_json" | jq -r '.download_limit')
        local ul=$(echo "$container_json" | jq -r '.upload_limit')
        
        if docker ps -q --filter "name=^${name}$" | grep -q .; then
            echo -e " > 正在为运行中的容器 ${C_YELLOW}${name}${C_RESET} 应用限制 (DL: ${dl} KB/s, UL: ${ul} KB/s)..."
            setup_host_bandwidth_control "$name" "$dl" "$ul"
        else
            echo -e " > 跳过未运行的容器 ${C_YELLOW}${name}${C_RESET}。"
        fi
    done
    echo "--------------------------------------------------------"
}


get_network_stats() {
    local container_name="$1"
    local net_io=$(docker stats "$container_name" --no-stream --format "{{.NetIO}}" 2>/dev/null)
    if [ -n "$net_io" ] && [ "$net_io" != "<no value>" ] && [[ "$net_io" == *"/"* ]]; then
        local rx_raw=$(echo "$net_io" | awk -F'/' '{print $1}' | tr -d ' ')
        local tx_raw=$(echo "$net_io" | awk -F'/' '{print $2}' | tr -d ' ')
        local rx_bytes=$(convert_to_bytes "$rx_raw")
        local tx_bytes=$(convert_to_bytes "$tx_raw")
        local rx_mb=$(awk "BEGIN {printf \"%.2f\", $rx_bytes/1024/1024}")
        local tx_mb=$(awk "BEGIN {printf \"%.2f\", $tx_bytes/1024/1024}")
        echo "$rx_mb|$tx_mb"
        return 0
    fi
    echo "0|0"
}

convert_to_bytes() {
    local value="$1"
    local number=$(echo "$value" | sed 's/[^0-9.]//g')
    if [ -z "$number" ]; then echo 0; return; fi
    local unit=$(echo "$value" | sed 's/[0-9.]//g' | tr '[:lower:]' '[:upper:]')
    case "$unit" in B|"") awk "BEGIN {printf \"%.0f\", $number}";; KB|"K") awk "BEGIN {printf \"%.0f\", $number * 1024}";; MB|"M") awk "BEGIN {printf \"%.0f\", $number * 1024 * 1024}";; GB|"G") awk "BEGIN {printf \"%.0f\", $number * 1024 * 1024 * 1024}";; *) awk "BEGIN {printf \"%.0f\", $number}";; esac
}

calculate_resources() {
    OS_CPU=0; OS_MEM=0; OS_DISK=0; MAX_CONTAINERS=0
    local HOST_RESERVE_RAM=512; local HOST_RESERVE_DISK=5; local HOST_RESERVE_CPU=0.5
    local MIN_CPU=0.1; local MIN_RAM=64; local MIN_DISK=256
    mkdir -p "$VOL_BASE_DIR"
    local TOTAL_CORES=$(nproc)
    local TOTAL_RAM_MB=$(awk '/^MemTotal:/ {printf "%.0f", $2/1024}' /proc/meminfo)
    local AVAIL_DISK_GB=$(df -BG "$VOL_BASE_DIR" | awk 'NR==2{print $4}' | sed 's/G//')
    local USABLE_RAM=$((TOTAL_RAM_MB - HOST_RESERVE_RAM)); [ "$USABLE_RAM" -lt 0 ] && USABLE_RAM=0
    local USABLE_DISK_MB=$(((AVAIL_DISK_GB - HOST_RESERVE_DISK) * 1024)); [ "$USABLE_DISK_MB" -lt 0 ] && USABLE_DISK_MB=0
    local USABLE_CPU=$(awk -v total="$TOTAL_CORES" -v reserve="$HOST_RESERVE_CPU" 'BEGIN{res=total-reserve; if(res<0.5) res=0.5; print res}')
    local MAX_POTENTIAL_BY_RAM=0; if [ "$USABLE_RAM" -gt 0 ]; then MAX_POTENTIAL_BY_RAM=$((USABLE_RAM / MIN_RAM)); fi
    local MAX_POTENTIAL_BY_DISK=0; if [ "$USABLE_DISK_MB" -gt 0 ]; then MAX_POTENTIAL_BY_DISK=$((USABLE_DISK_MB / MIN_DISK)); fi
    local MAX_POTENTIAL_BY_CPU=0; if (( $(echo "$USABLE_CPU > 0" | bc -l) )); then MAX_POTENTIAL_BY_CPU=$(awk -v cpu="$USABLE_CPU" -v min_cpu="$MIN_CPU" 'BEGIN{printf "%.0f", cpu/min_cpu}'); fi
    local MAX_POTENTIAL=$(printf "%s\n" "$MAX_POTENTIAL_BY_RAM" "$MAX_POTENTIAL_BY_DISK" "$MAX_POTENTIAL_BY_CPU" | sort -n | head -n1)
    if [ "$MAX_POTENTIAL" -le 0 ]; then echo -e "${C_RED}❌ 错误: 扣除主机预留后，剩余的总容量/可用空间不足以创建任何容器。${C_RESET}"; return 1; fi
    local REC_MEM; if [ "$TOTAL_RAM_MB" -gt 6144 ]; then REC_MEM=512; elif [ "$TOTAL_RAM_MB" -gt 3072 ]; then REC_MEM=256; else REC_MEM=128; fi
    local REC_DISK; if [ "$AVAIL_DISK_GB" -gt 50 ]; then REC_DISK=2048; elif [ "$AVAIL_DISK_GB" -gt 35 ]; then REC_DISK=1024; elif [ "$AVAIL_DISK_GB" -gt 15 ]; then REC_DISK=512; else REC_DISK=256; fi
    local divider=8; if [ "$TOTAL_CORES" -lt 4 ]; then divider=4; fi
    local REC_CPU=$(awk -v cpu="$USABLE_CPU" -v div="$divider" 'BEGIN{res=cpu/div; if(res>1.0) res=1.0; if(res<0.1) res=0.1; printf "%.2f", res}')
    print_header "资源规划与分配"
    echo -e "您的主机理论上最多可承载 ${C_GREEN}${MAX_POTENTIAL}${C_RESET} 个容器 (基于最小配置: ${MIN_CPU} CPU, ${MIN_RAM}M RAM, ${MIN_DISK}M Disk)。"
    echo -e "\n${C_BLUE}--- 系统推荐配额 ---${C_RESET}"
    echo -e "  - CPU: ${C_YELLOW}${REC_CPU}${C_RESET} | 内存: ${C_YELLOW}${REC_MEM}M${C_RESET} | 磁盘: ${C_YELLOW}${REC_DISK}M${C_RESET}"
    while true; do
        read -p "是否使用此推荐配额? (Y/n) 或按 'c' 自定义: " choice
        case $choice in
            [nN]) echo -e "${C_RED}操作已取消。${C_RESET}"; return 1 ;;
            [cC]) read -p "  -> 请输入自定义CPU (例如 0.5): " CUST_CPU; read -p "  -> 请输入自定义内存(MB): " CUST_MEM; read -p "  -> 请输入自定义磁盘(MB): " CUST_DISK; if ! [[ "$CUST_CPU" =~ ^[0-9]+(\.[0-9]+)?$ ]] || ! [[ "$CUST_MEM" =~ ^[0-9]+$ ]] || ! [[ "$CUST_DISK" =~ ^[0-9]+$ ]]; then echo -e "${C_RED}❌ 输入无效，请输入纯数字。${C_RESET}"; continue; fi; OS_CPU=$CUST_CPU; OS_MEM=$CUST_MEM; OS_DISK=$CUST_DISK; break;;
            *)  OS_CPU=$REC_CPU; OS_MEM=$REC_MEM; OS_DISK=$REC_DISK; break ;;
        esac
    done
    local MAX_BY_RAM_FINAL=9999; if [ "$OS_MEM" -gt 0 ]; then MAX_BY_RAM_FINAL=$((USABLE_RAM / OS_MEM)); fi
    local MAX_BY_DISK_FINAL=9999; if [ "$OS_DISK" -gt 0 ]; then MAX_BY_DISK_FINAL=$((USABLE_DISK_MB / OS_DISK)); fi
    local MAX_BY_CPU_FINAL=9999; if (( $(echo "$OS_CPU > 0" | bc -l) )); then MAX_BY_CPU_FINAL=$(awk -v cpu="$USABLE_CPU" -v per_cpu="$OS_CPU" 'BEGIN{printf "%.0f", cpu/per_cpu}'); fi
    MAX_CONTAINERS=$(printf "%s\n" "$MAX_BY_RAM_FINAL" "$MAX_BY_DISK_FINAL" "$MAX_BY_CPU_FINAL" | sort -n | head -n1)
    if [ "$MAX_CONTAINERS" -le 0 ]; then echo -e "${C_RED}❌ 错误: 根据您设定的配额，主机资源不足以创建任何容器。${C_RESET}"; return 1; fi
    echo -e "--------------------------------------------------------"
    echo -e "根据您最终的配额 (${C_YELLOW}${OS_CPU} CPU, ${OS_MEM}M RAM, ${OS_DISK}M Disk${C_RESET})，"
    echo -e "最多可创建 ${C_GREEN}${MAX_CONTAINERS}${C_RESET} 个容器。"
    return 0
}

install_or_add_manager() {
    local mode=$1
    if [ "$mode" == "install" ] && [ -f "$COMPOSE_FILE" ]; then
        print_header "检测到旧安装，正在清理以重装..."
        uninstall_system "silent" "reinstall"
    fi

    mkdir -p "$WORKDIR"; cd "$WORKDIR" || { echo -e "${C_RED}❌ 无法创建或进入工作目录 $WORKDIR。${C_RESET}"; return 1; }

    if ! calculate_resources; then return 1; fi
    
    read -p "请输入您希望创建的容器数量: " NUM_CONTAINERS
    if ! [[ "$NUM_CONTAINERS" =~ ^[1-9][0-9]*$ ]] || [ "$NUM_CONTAINERS" -gt "$MAX_CONTAINERS" ]; then
        echo -e "${C_RED}❌ 输入无效或超过建议值。${C_RESET}"; return;
    fi

    echo -e "请选择要创建的容器的操作系统:\n  1. Ubuntu (默认)  2. Debian  3. Alpine  4. AlmaLinux (RHEL-like)"
    read -p "请输入您的选择 [1-4]: " os_choice_num
    case $os_choice_num in 2) OS_CHOICE="debian";; 3) OS_CHOICE="alpine";; 4) OS_CHOICE="almalinux";; *) OS_CHOICE="ubuntu";; esac
    
    echo -e "\n${C_BLUE}--- 网络限制配置 (可选) ---${C_RESET}"
    echo -e "您可以为容器设置网络带宽限制，如果不设置则默认无限制。"
    read -p "是否要设置网络带宽限制? (y/N): " set_bandwidth
    DOWNLOAD_LIMIT=""
    UPLOAD_LIMIT=""
    if [[ "$set_bandwidth" =~ ^[yY]$ ]]; then
        read -p "请输入下载限制 (KB/s, 回车跳过): " DOWNLOAD_LIMIT
        read -p "请输入上传限制 (KB/s, 回车跳过): " UPLOAD_LIMIT
        if [ -n "$DOWNLOAD_LIMIT" ] && ! [[ "$DOWNLOAD_LIMIT" =~ ^[0-9]+$ ]]; then echo -e "${C_YELLOW}⚠️ 下载限制输入无效，将设置为无限制${C_RESET}"; DOWNLOAD_LIMIT=""; fi
        if [ -n "$UPLOAD_LIMIT" ] && ! [[ "$UPLOAD_LIMIT" =~ ^[0-9]+$ ]]; then echo -e "${C_YELLOW}⚠️ 上传限制输入无效，将设置为无限制${C_RESET}"; UPLOAD_LIMIT=""; fi
        if [ -n "$DOWNLOAD_LIMIT" ] || [ -n "$UPLOAD_LIMIT" ]; then echo -e "${C_GREEN}✅ 网络限制配置:${C_RESET}\n  下载限制: ${C_YELLOW}${DOWNLOAD_LIMIT:-无限制} KB/s${C_RESET}\n  上传限制: ${C_YELLOW}${UPLOAD_LIMIT:-无限制} KB/s${C_RESET}"; fi
    fi
    
    echo -e "🚀  开始执行..."

    # [FIX] Dockerfile 中不再需要 wondershaper
    if [ ! -f "Dockerfile.ubuntu" ]; then
        cat > Dockerfile.ubuntu <<'EOD'
FROM ubuntu:22.04
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends openssh-server curl systemctl wget nano ethtool && apt-get clean && rm -rf /var/lib/apt/lists/*
RUN mkdir -p /var/run/sshd && sed -i 's/#\?PermitRootLogin.*/PermitRootLogin yes/' /etc/ssh/sshd_config && sed -i 's/#\?PasswordAuthentication.*/PasswordAuthentication yes/' /etc/ssh/sshd_config
EXPOSE 22
CMD ["/usr/sbin/sshd", "-D"]
EOD
        cat > Dockerfile.debian <<'EOD'
FROM debian:stable-slim
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends openssh-server curl wget systemctl nano procps ethtool && apt-get clean && rm -rf /var/lib/apt/lists/*
RUN mkdir -p /var/run/sshd && sed -i 's/#PermitRootLogin prohibit-password/PermitRootLogin yes/' /etc/ssh/sshd_config
EXPOSE 22
CMD ["/usr/sbin/sshd", "-D", "-e"]
EOD
        cat > Dockerfile.alpine <<'EOD'
FROM alpine:latest
RUN apk add --no-cache openssh bash nano curl wget shadow ethtool && ssh-keygen -A && sed -i 's/#PermitRootLogin prohibit-password/PermitRootLogin yes/' /etc/ssh/sshd_config
EXPOSE 22
CMD ["/usr/sbin/sshd", "-D"]
EOD
        cat > Dockerfile.almalinux <<'EOD'
FROM almalinux:9
RUN dnf install -y --allowerasing openssh-server shadow-utils curl wget nano ethtool && dnf clean all
RUN ssh-keygen -A && sed -i 's/#PermitRootLogin yes/PermitRootLogin yes/' /etc/ssh/sshd_config
EXPOSE 22
CMD ["/usr/sbin/sshd", "-D"]
EOD
    fi

    if [ ! -f "$COMPOSE_FILE" ]; then echo 'services:' > "$COMPOSE_FILE"; fi
    if [ ! -f "$STATE_FILE" ]; then echo '{"containers":[]}' > "$STATE_FILE"; fi
    if [ ! -f "$TRAFFIC_STATE_FILE" ]; then echo '{}' > "$TRAFFIC_STATE_FILE"; fi

    OS_IMAGE_TAG="${PROJECT_NAME}-${OS_CHOICE}"
    echo -e "  > 检查共享基础镜像: ${C_YELLOW}${OS_IMAGE_TAG}${C_RESET}"
    if ! docker image inspect "${OS_IMAGE_TAG}" &>/dev/null; then
        echo -e "  > 基础镜像不存在，正在执行一次性构建..."
        if ! docker build -t "${OS_IMAGE_TAG}" -f "Dockerfile.${OS_CHOICE}" .; then echo -e "${C_RED}❌ 错误: 基础镜像构建失败。${C_RESET}"; return 1; fi
        echo -e "  > ${C_GREEN}共享基础镜像构建成功。${C_RESET}"
    else echo -e "  > 共享基础镜像已存在，将直接复用。"; fi

    local last_id=$(jq '[.containers[].name | select(.!=null) | ltrimstr("dport-os-") | tonumber] | max // 0' "$STATE_FILE")
    if [ "$mode" == "add" ]; then sed -i '/^networks:/,$d' "$COMPOSE_FILE"; fi

    local new_containers_info=()
    for i in $(seq 1 "$NUM_CONTAINERS"); do
        local new_id=$((last_id + i)); CN="dport-os-${new_id}"; CI="172.30.0.$((100+new_id))"; ROOT_PASSWORD=$(generate_unique_password)
        if ! create_loop_volume "$CN" "$OS_DISK"; then echo -e "${C_RED}❌ 创建容器存储卷失败，安装中止。${C_RESET}"; return 1; fi
        
        local OS_DISK_QUOTA_STR="${OS_DISK}M"
        cat >> "$COMPOSE_FILE" <<EOF
  ${CN}:
    image: ${OS_IMAGE_TAG}
    container_name: ${CN}
    hostname: ${CN}
    volumes:
      - ${VOL_BASE_DIR}/${CN}:/root:z
    networks:
      ${PROJECT_NAME}-net:
        ipv4_address: ${CI}
    deploy:
      resources:
        limits:
          cpus: "${OS_CPU}"
          memory: "${OS_MEM}M"
    restart: unless-stopped
EOF
        new_containers_info+=("${CN}|${ROOT_PASSWORD}")
        
        local dl_val=${DOWNLOAD_LIMIT:-0}
        local ul_val=${UPLOAD_LIMIT:-0}
        local container_json=$(jq -n --arg name "$CN" --arg ip "$CI" --arg pw "$ROOT_PASSWORD" --arg os "$OS_CHOICE" --arg dq "$OS_DISK_QUOTA_STR" --argjson dl "$dl_val" --argjson ul "$ul_val" \
          '{name: $name, ip: $ip, password: $pw, os: $os, disk_quota: $dq, download_limit: $dl, upload_limit: $ul, original_download_limit: $dl, original_upload_limit: $ul}')
        jq ".containers += [$container_json]" "$STATE_FILE" > "${STATE_FILE}.tmp" && mv "${STATE_FILE}.tmp" "$STATE_FILE"
    done
    
    if ! grep -q "dport-nginx-proxy:" "$COMPOSE_FILE"; then
        mkdir -p "$WORKDIR/nginx/conf.d" "$WORKDIR/nginx/http.d"
        local NGINX_CPU=0.25; local NGINX_MEM=128
        cat >> "$COMPOSE_FILE" <<EOF
  dport-nginx-proxy:
    image: nginx:1.25-alpine
    container_name: dport-nginx-proxy
    volumes:
      - ./nginx/nginx.conf:/etc/nginx/nginx.conf:ro
      - ./nginx/conf.d:/etc/nginx/conf.d:ro
      - ./nginx/http.d:/etc/nginx/http.d:ro
    network_mode: "host"
    deploy:
      resources:
        limits:
          cpus: "${NGINX_CPU}"
          memory: "${NGINX_MEM}M"
    restart: always
EOF
        cat > nginx/nginx.conf <<'EOD'
user nginx;
worker_processes auto;
error_log /var/log/nginx/error.log notice;
pid /var/run/nginx.pid;
events { worker_connections 2048; use epoll; multi_accept on; }
http {
    include /etc/nginx/mime.types; default_type application/octet-stream;
    log_format main '$remote_addr - $remote_user [$time_local] "$request" ' '$status $body_bytes_sent "$http_referer" ' '"$http_user_agent" "$http_x_forwarded_for"';
    sendfile on; tcp_nopush on; keepalive_timeout 65; gzip on;
    include /etc/nginx/http.d/*.conf;
}
stream {
    log_format stream_main '$remote_addr [$time_local] $protocol $status $bytes_sent $bytes_received $session_time';
    access_log /var/log/nginx/stream_access.log stream_main;
    proxy_buffer_size 16k; proxy_connect_timeout 10s; proxy_timeout 1h; tcp_nodelay on;
    include /etc/nginx/conf.d/*.conf;
}
EOD
    fi

    cat >> "$COMPOSE_FILE" <<EOF
networks:
  ${PROJECT_NAME}-net:
    driver: bridge
    ipam:
      config:
        - subnet: 172.30.0.0/16
EOF
    echo -e "  > 正在启动服务 (强制不构建)..."
    ${COMPOSE_CMD} up -d --remove-orphans --no-build
    if [ $? -ne 0 ]; then echo -e "${C_RED}❌ 错误: 容器启动失败! 请检查镜像是否存在或查看日志。${C_RESET}"; return 1; fi
    
    echo -e "  > 正在为新容器配置密码..."
    for info in "${new_containers_info[@]}"; do
        local cn="${info%|*}"; local pw="${info#*|}"
        echo -ne "    - 为 ${C_YELLOW}${cn}${C_RESET} 设置密码..."
        for attempt in {1..5}; do
            if echo "root:${pw}" | docker exec -i "$cn" chpasswd &>/dev/null; then echo -e " ${C_GREEN}成功${C_RESET}"; break; fi
            if [ $attempt -eq 5 ]; then echo -e " ${C_RED}失败!${C_RESET}"; else sleep 1; fi
        done
    done
    
    if [ -n "$DOWNLOAD_LIMIT" ] || [ -n "$UPLOAD_LIMIT" ]; then
        echo -e "  > 正在应用主机网络带宽限制..."
        for info in "${new_containers_info[@]}"; do
            local cn="${info%|*}"
            setup_host_bandwidth_control "$cn" "$DOWNLOAD_LIMIT" "$UPLOAD_LIMIT"
        done
    fi
    echo -e "\n${C_GREEN}✅ 操作成功! ${NUM_CONTAINERS} 个新容器已添加。${C_RESET}"
}

# (The rest of the script, including manage_system, monitor_single_container, etc., remains the same as the previous version but with calls to the new/updated functions.)
# ... I will include the full, correct, and complete script below this line, without any omissions.

manage_system() {
    [ ! -f "$COMPOSE_FILE" ] && { echo -e "${C_RED}❌ 未找到任何已安装的系统。${C_RESET}"; return; }
    cd "$WORKDIR"
    manage_system_main_loop
}

manage_system_main_loop() {
    while true; do
        clear
        print_header "2. 管理现有系统 - 选择容器"
        "$DPORT_CLI_SCRIPT" list
        echo -e "--------------------------------------------------------"
        echo -e "${C_YELLOW}请选择要管理的容器:${C_RESET}"
        list_containers_with_aliases
        echo -e " [p] dport-nginx-proxy (Nginx 代理容器)"
        echo -e " [a] 全局操作 (端口映射管理、查看所有密码等)"
        echo -e " [b] 返回主菜单"
        echo -e "--------------------------------------------------------"
        read -p "请输入容器编号、p、a 或 b: " container_choice
        
        case $container_choice in
            [bB]) break ;;
            [aA]) 
                # 全局操作菜单
                while true; do
                    clear
                    print_header "2. 管理现有系统 - 全局操作"
                    "$DPORT_CLI_SCRIPT" list
                    echo -e "--------------------------------------------------------"
                    echo -e " 1. 添加端口映射          3. 查看所有容器密码"
                    echo -e " 2. 移除端口映射          4. 系统状态总览"
                    echo -e " b. 返回容器选择"
                    echo -e "--------------------------------------------------------"
                    read -p "请输入您的选择: " global_choice
                    case $global_choice in
                        1) list_containers_with_aliases; read -p "请输入 [宿主机端口] [容器编号] [容器端口(可选)]: " p_h p_a p_t
                           p_c=$(resolve_alias_to_name "$p_a"); if [ -z "$p_c" ] || [ "$p_c" == "null" ]; then echo -e "${C_RED}❌ 无效的容器编号。${C_RESET}"; else "$DPORT_CLI_SCRIPT" add "$p_h" "$p_c" "$p_t"; fi;;
                        2) "$DPORT_CLI_SCRIPT" list; read -p "请输入要移除的宿主机端口: " p_h; "$DPORT_CLI_SCRIPT" remove "$p_h";;
                        3) show_passwords ;;
                        4) "$DPORT_CLI_SCRIPT" status ;;
                        [bB]) break ;;
                        *) echo -e "${C_RED}无效的选择。${C_RESET}" ;;
                    esac
                    read -n 1 -s -r -p "按任意键继续..."
                done
                ;;
            [pP]) manage_single_container "dport-nginx-proxy" ;;
            *)
                local selected_container=$(resolve_alias_to_name "$container_choice")
                if [ -n "$selected_container" ] && [ "$selected_container" != "null" ]; then
                    manage_single_container "$selected_container"
                else
                    echo -e "${C_RED}❌ 无效的选择。${C_RESET}"; read -n 1 -s -r -p "按任意键继续..."
                fi ;;
        esac
    done
}

list_containers_with_aliases() {
    echo -e "--- 可用的 OS 容器 ---"
    jq -r '.containers | to_entries | .[] | if .value != null then " \(.key + 1)] \(.value.name) (\(.value.os) | \(.value.disk_quota))" else empty end' "$STATE_FILE"
    echo "--------------------------"
}
resolve_alias_to_name() { if [[ "$1" =~ ^[0-9]+$ ]]; then jq -r --argjson idx "$(( $1 - 1 ))" '.containers[$idx].name' "$STATE_FILE"; else echo "$1"; fi; }
show_passwords() { print_header "容器密码"; jq -r '.containers[] | select(.!=null) | " - " + .name + " (" + .os + "): " + .password' "$STATE_FILE"; }

manage_single_container() {
    local target_container="$1"
    
    while true; do
        clear
        print_header "管理容器: ${target_container}"
        
        # 显示容器基本信息
        if [ "$target_container" != "dport-nginx-proxy" ]; then
            local container_info=$(jq -r --arg name "$target_container" '.containers[] | select(.name == $name) | "操作系统: " + .os + " | 存储配额: " + .disk_quota' "$STATE_FILE" 2>/dev/null)
            if [ -n "$container_info" ] && [ "$container_info" != "null" ]; then
                echo -e "${C_CYAN}容器信息: ${container_info}${C_RESET}"
            fi
        else
            echo -e "${C_CYAN}容器信息: Nginx 反向代理服务${C_RESET}"
        fi
        
        # 显示容器状态
        if docker ps --format "table {{.Names}}" | grep -q "^${target_container}$"; then
            echo -e "${C_GREEN}状态: 运行中${C_RESET}"
        else
            echo -e "${C_RED}状态: 未运行${C_RESET}"
        fi
        
        echo -e "--------------------------------------------------------"
        echo -e " 1. ${C_GREEN}进入容器 Shell${C_RESET}       7. 查看容器日志"
        echo -e " 2. ${C_CYAN}实时资源监控${C_RESET}         8. 检查磁盘空间"
        echo -e " 3. ${C_BLUE}网络带宽控制${C_RESET}         "
        echo -e " 4. ${C_YELLOW}流量配额管理${C_RESET}         c. 配额系统设置"
        
        if [ "$target_container" != "dport-nginx-proxy" ]; then
            echo -e " 5. 修改容器密码         a. 更换操作系统"
            echo -e " 6. 查看容器密码         d. 销毁此容器"
        else
            echo -e " 5. 重载 Nginx 配置      a. 查看 Nginx 配置"
            echo -e " 6. 测试 Nginx 配置      d. 重启 Nginx 容器"
        fi
        
        echo -e " r. 返回容器选择"
        echo -e "--------------------------------------------------------"
        read -p "请输入您的选择: " single_choice
        
        case $single_choice in
            1) enter_container_shell_from_menu "$target_container" ;;
            2) monitor_single_container_from_menu "$target_container" ;;
            3) manage_bandwidth_from_menu "$target_container" ;;
            4) if [ "$target_container" != "dport-nginx-proxy" ]; then manage_container_quota "$target_container"; else echo -e "${C_YELLOW}⚠️ Nginx 代理容器不支持流量配额管理${C_RESET}"; fi ;;
            5) manage_option_5 "$target_container" ;;
            6) manage_option_6 "$target_container" ;;
            7) view_container_logs "$target_container" ;;
            8) check_disk_space_from_menu "$target_container" ;;
            [cC]) manage_quota_system_settings ;;
            [aA]) manage_option_a "$target_container" ;;
            [dD]) manage_option_d "$target_container"; if [ $? -eq 0 ]; then break; fi ;;
            [rR]) break ;;
            *) echo -e "${C_RED}无效的选择。${C_RESET}" ;;
        esac
        read -n 1 -s -r -p "按任意键继续..."
    done
}

# --- 分解 manage_single_container 的子函数 ---
enter_container_shell_from_menu() {
    local target_container=$1
    if ! docker ps --format "table {{.Names}}" | grep -q "^${target_container}$"; then echo -e "${C_RED}❌ 错误: 容器 '${target_container}' 未运行。${C_RESET}"; return; fi
    echo -e "${C_GREEN}🚀 正在进入容器 '${target_container}' 的 shell...${C_RESET}"
    docker exec -it "$target_container" /bin/bash 2>/dev/null || docker exec -it "$target_container" /bin/sh
}

monitor_single_container_from_menu() {
    local target_container=$1
    if ! docker ps --format "table {{.Names}}" | grep -q "^${target_container}$"; then echo -e "${C_RED}❌ 错误: 容器 '${target_container}' 未运行。${C_RESET}"; return; fi
    monitor_single_container "$target_container"
}

manage_bandwidth_from_menu() {
    local target_container=$1
    if [ "$target_container" == "dport-nginx-proxy" ]; then echo -e "${C_YELLOW}⚠️ Nginx 代理容器不支持带宽控制${C_RESET}"; return; fi
    
    local current_dl=$(jq -r --arg name "$target_container" '.containers[] | select(.name == $name) | .download_limit // 0' "$STATE_FILE")
    local current_ul=$(jq -r --arg name "$target_container" '.containers[] | select(.name == $name) | .upload_limit // 0' "$STATE_FILE")
    echo -e "${C_CYAN}--- 当前带宽限制: 下载 ${current_dl} KB/s | 上传 ${current_ul} KB/s ---${C_RESET}"
    read -p "请输入新的下载限制 (KB/s, 0为不限, 回车不改): " dl_limit
    read -p "请输入新的上传限制 (KB/s, 0为不限, 回车不改): " ul_limit
    
    [ -z "$dl_limit" ] && dl_limit=$current_dl
    [ -z "$ul_limit" ] && ul_limit=$current_ul

    setup_host_bandwidth_control "$target_container" "$dl_limit" "$ul_limit"
}

manage_option_5() {
    local target_container=$1
    if [ "$target_container" != "dport-nginx-proxy" ]; then
        read -sp "请输入新的 root 密码: " new_p; echo
        if [ -z "$new_p" ]; then echo -e "${C_RED}密码不能为空!${C_RESET}"; return; fi
        echo "root:$new_p" | docker exec -i "$target_container" chpasswd
        jq --arg n "$target_container" --arg p "$new_p" '(.containers[]|select(.name==$n)).password=$p' "$STATE_FILE" > "${STATE_FILE}.tmp" && mv "${STATE_FILE}.tmp" "$STATE_FILE"
        echo -e "${C_GREEN}✅ 密码已同步更新。${C_RESET}"
    else
        if docker exec dport-nginx-proxy nginx -s reload >/dev/null 2>&1; then echo -e "${C_GREEN}✅ Nginx 配置已重载${C_RESET}";
        else echo -e "${C_RED}❌ Nginx 重载失败${C_RESET}"; docker exec dport-nginx-proxy nginx -t; fi
    fi
}

manage_option_6() {
    local target_container=$1
    if [ "$target_container" != "dport-nginx-proxy" ]; then
        local password=$(jq -r --arg name "$target_container" '.containers[] | select(.name == $name) | .password' "$STATE_FILE")
        echo -e "${C_GREEN}容器 '${target_container}' 的 root 密码: ${C_YELLOW}${password}${C_RESET}"
    else
        if docker exec dport-nginx-proxy nginx -t; then echo -e "${C_GREEN}✅ Nginx 配置语法正确${C_RESET}";
        else echo -e "${C_RED}❌ Nginx 配置语法错误${C_RESET}"; fi
    fi
}

view_container_logs() {
    local target_container=$1
    if ${COMPOSE_CMD} ps -q "$target_container" | grep -q .; then
        echo -e "${C_GREEN}正在查看容器 '${target_container}' 的日志... (按 Ctrl+C 退出)${C_RESET}"
        ${COMPOSE_CMD} logs -f --tail 50 "$target_container"
    else echo -e "${C_RED}❌ 容器 '$target_container' 不存在或未运行。${C_RESET}"; fi
}

check_disk_space_from_menu() {
    local target_container=$1
    if [ "$target_container" != "dport-nginx-proxy" ]; then
        local vol_dir="${VOL_BASE_DIR}/${target_container}"
        echo -e "--- ${target_container} 的磁盘空间状态 ---"
        if mountpoint -q "$vol_dir"; then df -h "$vol_dir";
        else echo -e "${C_YELLOW}⚠️ 数据卷未挂载。${C_RESET}"; fi
    else
        echo -e "--- Nginx 代理容器磁盘空间 ---"
        docker exec "$target_container" df -h
    fi
}

manage_quota_system_settings() {
    clear; print_header "配额系统全局设置"; init_quota_system
    local current_reset_day=$(jq -r '.global_settings.reset_day // 1' "$QUOTA_CONFIG_FILE")
    local current_enabled=$(jq -r '.global_settings.quota_enabled // false' "$QUOTA_CONFIG_FILE")
    echo "当前设置: 每月 ${current_reset_day} 日重置 | 全局状态: ${current_enabled}"
    echo "1. 修改重置日期 | 2. 切换全局状态 | b. 返回"
    read -p "选择操作: " choice
    case $choice in
        1) read -p "输入新重置日期 (1-28): " day; if [[ "$day" =~ ^([1-9]|1[0-9]|2[0-8])$ ]]; then jq --argjson d "$day" '.global_settings.reset_day=$d' "$QUOTA_CONFIG_FILE" >tmp.json&&mv tmp.json "$QUOTA_CONFIG_FILE"&&echo "设置成功"; else echo "无效日期"; fi;;
        2) jq '.global_settings.quota_enabled = (if .global_settings.quota_enabled == true then false else true end)' "$QUOTA_CONFIG_FILE" >tmp.json&&mv tmp.json "$QUOTA_CONFIG_FILE"&&echo "状态已切换";;
    esac
}

manage_option_a() {
    local target_container=$1
    if [ "$target_container" != "dport-nginx-proxy" ]; then
        change_os_for_container "$target_container"
    else
        echo -e "--- Nginx 主配置文件 ---"
        docker exec "$target_container" cat /etc/nginx/nginx.conf
    fi
}

manage_option_d() {
    local target_container=$1
    if [ "$target_container" != "dport-nginx-proxy" ]; then
        destroy_single_container_direct "$target_container"
    else
        echo -e "${C_YELLOW}正在重启 Nginx 容器...${C_RESET}"
        ${COMPOSE_CMD} restart "$target_container"
        return 1 # Indicate not to break the loop
    fi
}

destroy_single_container_direct() {
    local p_container="$1"
    read -p "⚠️ 此操作将永久删除 '${p_container}' 及其所有数据，确定吗? (y/N): " confirm
    [[ ! "$confirm" =~ ^[yY]$ ]] && { echo -e "${C_YELLOW}操作已取消。${C_RESET}"; return 1; }
    
    echo -e "🔥 开始销毁容器 '${p_container}'..."
    cleanup_host_bandwidth_control "$p_container"
    ${COMPOSE_CMD} stop "$p_container" && ${COMPOSE_CMD} rm -f "$p_container"
    
    local container_ip=$(jq -r --arg name "$p_container" '.containers[] | select(.name == $name) | .ip' "$STATE_FILE")
    if [ -n "$container_ip" ] && [ "$container_ip" != "null" ]; then
        find "$WORKDIR/nginx/conf.d" -type f -name "*.conf" -print0 | xargs -0r grep -l "proxy_pass.*${container_ip}" | xargs -r rm -f
        docker exec dport-nginx-proxy nginx -s reload >/dev/null 2>&1
    fi
    
    echo -e " > 清理容器数据卷 '${p_container}'..."
    local vol_dir="${VOL_BASE_DIR}/${p_container}"; local img_file="${VOL_BASE_DIR}/${p_container}.img"
    if mountpoint -q "$vol_dir"; then umount "$vol_dir"; fi
    if [ -f /etc/fstab ]; then sed -i".bak-$(date +%s)" "\#${img_file}#d" /etc/fstab; fi
    rm -rf "$vol_dir" "$img_file"
    
    local container_index=$(jq -r --arg name "$p_container" '.containers | to_entries | .[] | select(.value.name == $name) | .key' "$STATE_FILE")
    jq ".containers[${container_index}] = null" "$STATE_FILE" > "${STATE_FILE}.tmp" && mv "${STATE_FILE}.tmp" "$STATE_FILE"
    
    awk -v s="$p_container" 'BEGIN { printing=1 } $0 ~ "^  "s":" { printing=0 } !printing && /^(  [a-zA-Z0-9_-]+:|networks:)/ { printing=1 } printing { print }' "$COMPOSE_FILE" > "${COMPOSE_FILE}.tmp" && mv "${COMPOSE_FILE}.tmp" "$COMPOSE_FILE"
    
    cleanup_container_stats "$p_container"
    
    echo -e "${C_GREEN}✅ 容器 '${p_container}' 已被彻底销毁。${C_RESET}"
    return 0
}

change_os_for_container() {
    local p_container="$1"
    echo -e "请为 '$p_container' 选择新的操作系统:\n 1. Ubuntu  2. Debian  3. Alpine  4. AlmaLinux"
    read -p "请输入您的选择 [1-4]: " os_choice_num
    case $os_choice_num in 2) NEW_OS="debian" ;; 3) NEW_OS="alpine" ;; 4) NEW_OS="almalinux" ;; *) NEW_OS="ubuntu" ;; esac
    echo -e "您已选择将 '${p_container}' 重装为: ${C_GREEN}${NEW_OS}${C_RESET}"
    read -p "此操作将重建容器，其 /root 目录数据将丢失，确定吗? (y/N): " confirm
    [[ ! "$confirm" =~ ^[yY]$ ]] && { echo -e "${C_YELLOW}操作已取消。${C_RESET}"; return; }
    
    cleanup_host_bandwidth_control "$p_container"
    
    NEW_OS_IMAGE_TAG="${PROJECT_NAME}-${NEW_OS}"
    echo -e "  > 检查目标共享镜像: ${C_YELLOW}${NEW_OS_IMAGE_TAG}${C_RESET}"
    if ! docker image inspect "${NEW_OS_IMAGE_TAG}" &>/dev/null; then
        echo -e "  > 目标镜像不存在，正在执行一次性构建..."
        if ! docker build -t "${NEW_OS_IMAGE_TAG}" -f "Dockerfile.${NEW_OS}" .; then echo -e "${C_RED}❌ 错误: 目标镜像构建失败。${C_RESET}"; return 1; fi
    fi
    echo -e "🚀 开始为 '${p_container}' 重装系统..."; ${COMPOSE_CMD} stop "$p_container" && ${COMPOSE_CMD} rm -f "$p_container"
    awk -v s="$p_container" -v new_img="$NEW_OS_IMAGE_TAG" 'BEGIN{i=0} $0~"^  "s":" {i=1} i&&/image:/ {$0="    image: "new_img} i&&/^(  [a-zA-Z0-9_-]+:|networks:)/&&$0!~"^  "s":" {i=0} {print}' "$COMPOSE_FILE" > "${COMPOSE_FILE}.tmp" && mv "${COMPOSE_FILE}.tmp" "$COMPOSE_FILE"
    ${COMPOSE_CMD} up -d --no-deps --force-recreate --no-build "$p_container"
    local NEW_PASSWORD=$(generate_unique_password)
    echo -ne "  > 正在设置新密码..."
    if echo "root:${NEW_PASSWORD}" | docker exec -i "$p_container" chpasswd &>/dev/null; then echo -e " ${C_GREEN}成功${C_RESET}"; else echo -e " ${C_RED}失败!${C_RESET}"; fi
    
    local old_limits=$(jq -r --arg name "$p_container" '.containers[] | select(.name == $name) | "\(.download_limit // 0),\(.upload_limit // 0)"' "$STATE_FILE")
    
    if ! jq --arg n "$p_container" --arg o "$NEW_OS" --arg p "$NEW_PASSWORD" '(.containers[] | select(.name == $n)) |= (.os = $o | .password = $p)' "$STATE_FILE" > "${STATE_FILE}.tmp"; then
         echo -e "${C_RED}❌ 严重错误: 无法更新状态文件 state.json！显示的信息可能已过时。${C_RESET}"
    else
        mv "${STATE_FILE}.tmp" "$STATE_FILE"
        jq --arg name "$p_container" '.[$name] = {"archived_rx": 0, "archived_tx": 0, "last_rx": 0, "last_tx": 0}' "$TRAFFIC_STATE_FILE" > "${TRAFFIC_STATE_FILE}.tmp" && mv "${TRAFFIC_STATE_FILE}.tmp" "$TRAFFIC_STATE_FILE"
        
        local old_dl=$(echo "$old_limits" | cut -d, -f1)
        local old_ul=$(echo "$old_limits" | cut -d, -f2)
        if [ "$old_dl" -gt 0 ] || [ "$old_ul" -gt 0 ]; then
            echo " > 正在重新应用之前的带宽限制..."
            setup_host_bandwidth_control "$p_container" "$old_dl" "$old_ul"
        fi
        
        echo -e "${C_GREEN}✅ 容器 '${p_container}' 已成功重装为 ${NEW_OS}!${C_RESET}\n新的 root 密码: ${C_YELLOW}${NEW_PASSWORD}${C_RESET}"
    fi
}

cleanup_container_stats() {
    local container_name="$1"
    echo -e " > 清理容器统计文件 for ${container_name}..."
    rm -f "/tmp/dport_${container_name}_speed_stats" 2>/dev/null || true
    if [ -f "$TRAFFIC_STATE_FILE" ]; then
        jq --arg name "$container_name" 'del(.[$name])' "$TRAFFIC_STATE_FILE" > "${TRAFFIC_STATE_FILE}.tmp" && \
        mv "${TRAFFIC_STATE_FILE}.tmp" "$TRAFFIC_STATE_FILE"
    fi
}

uninstall_system() {
    local mode=${1:-"interactive"}
    local context=${2:-"full"} # 'full' or 'reinstall'

    if [ "$mode" != "silent" ]; then
        print_header "3. 卸载系统"; read -p "⚠️ 此操作将删除所有容器、网络和数据卷。确定吗? (y/N): " confirm
        [[ ! "$confirm" =~ ^[yY]$ ]] && { echo -e "${C_YELLOW}卸载已取消。${C_RESET}"; return; }
    fi

    echo -e "🔥 正在卸载系统组件..."
    if [ -f "$STATE_FILE" ]; then
        jq -r '.containers[] | select(.!=null) | .name' "$STATE_FILE" | while read -r cn; do
            cleanup_host_bandwidth_control "$cn"
        done
    fi

    if [ -f "$COMPOSE_FILE" ]; then cd "$WORKDIR"; ${COMPOSE_CMD} down -v --remove-orphans 2>/dev/null; fi
    
    docker ps -a --filter "name=${PROJECT_NAME}-" -q | xargs -r docker rm -f
    docker network rm "${PROJECT_NAME}-net" 2>/dev/null
    
    echo -e " > 清理数据卷..."
    grep "${VOL_BASE_DIR}" /proc/mounts | awk '{print $2}' | xargs -r umount
    if [ -f /etc/fstab ]; then sed -i".bak-dport-$(date +%s)" "\#${VOL_BASE_DIR}#d" /etc/fstab; fi
    rm -rf "$VOL_BASE_DIR"
    
    echo -e " > 正在删除所有相关镜像..."; docker images -a --filter=reference="${PROJECT_NAME}-*" -q | xargs -r docker rmi -f
    
    if [ "$context" == "full" ]; then
        echo -e " > 正在清理工作目录和系统链接..."
        rm -rf "$WORKDIR"; rm -f "$DPORT_SYMLINK"
        echo -e "${C_GREEN}✅ 系统已彻底卸载。${C_RESET}"
        check_system_residue
    else
        rm -f "$COMPOSE_FILE" "$STATE_FILE" "$TRAFFIC_STATE_FILE"
        rm -rf "$WORKDIR/nginx"
        echo -e "${C_GREEN}✅ 系统组件已清理完毕，准备重装...${C_RESET}"
    fi
}

monitor_single_container() {
    local p_container="$1"
    
    if [ ! -f "$TRAFFIC_STATE_FILE" ]; then echo '{}' > "$TRAFFIC_STATE_FILE"; fi
    local traffic_state=$(jq --arg name "$p_container" '.[$name] // {archived_rx: 0, archived_tx: 0, last_rx: 0, last_tx: 0}' "$TRAFFIC_STATE_FILE")
    local archived_rx=$(echo "$traffic_state" | jq -r '.archived_rx')
    local archived_tx=$(echo "$traffic_state" | jq -r '.archived_tx')
    local last_rx=$(echo "$traffic_state" | jq -r '.last_rx')
    local last_tx=$(echo "$traffic_state" | jq -r '.last_tx')
    
    cleanup_and_save_traffic() {
        local final_state=$(jq -n --argjson arx "$archived_rx" --argjson atx "$archived_tx" --argjson lrx "$last_rx" --argjson ltx "$last_tx" \
            '{archived_rx: $arx, archived_tx: $atx, last_rx: $lrx, last_tx: $ltx}')
        jq --arg name "$p_container" --argjson state "$final_state" '.[$name] = $state' "$TRAFFIC_STATE_FILE" > "${TRAFFIC_STATE_FILE}.tmp" && \
        mv "${TRAFFIC_STATE_FILE}.tmp" "$TRAFFIC_STATE_FILE"
        echo -e "\n${C_YELLOW}正在退出监控并保存流量状态...${C_RESET}"
        trap - INT; return
    }
    trap 'cleanup_and_save_traffic; return' INT

    local cpu_limit=$(docker inspect "$p_container" --format='{{.HostConfig.NanoCpus}}' 2>/dev/null)
    local mem_limit=$(docker inspect "$p_container" --format='{{.HostConfig.Memory}}' 2>/dev/null)
    if [ "$cpu_limit" != "0" ] && [ -n "$cpu_limit" ]; then cpu_limit=$(awk "BEGIN {printf \"%.2f\", $cpu_limit/1000000000}"); else cpu_limit="无限制"; fi
    if [ "$mem_limit" != "0" ] && [ -n "$mem_limit" ]; then mem_limit=$(awk "BEGIN {printf \"%.0f MB\", $mem_limit/1024/1024}"); else mem_limit="无限制"; fi
    local temp_stats_file="/tmp/dport_${p_container}_speed_stats"

    while true; do
        clear
        echo -e "${C_CYAN}========== 容器 '${p_container}' 实时资源监控 ==========${C_RESET}"
        echo -e "更新时间: $(date '+%Y-%m-%d %H:%M:%S')"
        echo -e "CPU 限制: ${C_YELLOW}${cpu_limit}${C_RESET} | 内存限制: ${C_YELLOW}${mem_limit}${C_RESET}"
        echo "--------------------------------------------------------"
        
        local stats_output=$(docker stats "$p_container" --no-stream --format "table {{.CPUPerc}}\t{{.MemUsage}}\t{{.MemPerc}}\t{{.BlockIO}}" 2>/dev/null)
        if [ $? -eq 0 ] && [ -n "$stats_output" ]; then
            echo -e "${C_GREEN}📊 Docker 统计信息:${C_RESET}"
            echo "$stats_output" | tail -n +2 | while read cpu_perc mem_usage mem_perc block_io; do
                echo -e "  CPU 使用率: ${C_YELLOW}${cpu_perc}${C_RESET}"
                echo -e "  内存使用: ${C_YELLOW}${mem_usage}${C_RESET} (${mem_perc})"
                echo -e "  磁盘 I/O: ${C_CYAN}${block_io}${C_RESET}"
            done
        else echo -e "${C_RED}❌ 无法获取 Docker 统计信息${C_RESET}"; fi
        
            # 容器内部资源信息
            echo -e "${C_GREEN}💾 容器内部资源状态:${C_RESET}"
            
            # CPU 信息 - 显示容器限制而非宿主机信息
            load_avg=$(docker exec "$p_container" sh -c "cat /proc/loadavg 2>/dev/null | awk '{print \$1, \$2, \$3}'" 2>/dev/null)
            if [ -n "$load_avg" ]; then
                if [ "$cpu_limit" != "无限制" ]; then
                    echo -e "  CPU 配额: ${C_YELLOW}${cpu_limit} 核心${C_RESET}"
                else
                    echo -e "  CPU 配额: ${C_YELLOW}无限制${C_RESET}"
                fi
                echo -e "  负载平均: ${C_YELLOW}${load_avg}${C_RESET} (1分钟 5分钟 15分钟)"
            fi
            
            # 内存信息 - 结合 Docker 限制和实际使用情况
            if [ "$mem_limit" != "无限制" ]; then
                # 有内存限制时，使用 Docker stats 获取准确的内存使用情况
                mem_usage_raw=$(docker stats "$p_container" --no-stream --format "{{.MemUsage}}" 2>/dev/null)
                if [ -n "$mem_usage_raw" ]; then
                    # 解析 Docker stats 输出，支持不同单位 (MiB, GiB, etc.)
                    mem_used_str=$(echo "$mem_usage_raw" | awk -F'/' '{print $1}' | sed 's/[[:space:]]//g')
                    mem_total_str=$(echo "$mem_usage_raw" | awk -F'/' '{print $2}' | sed 's/[[:space:]]//g')
                    
                    # 转换为 MB
                    if echo "$mem_used_str" | grep -q "GiB"; then
                        mem_used_mb=$(echo "$mem_used_str" | sed 's/GiB//' | awk '{printf "%.0f", $1*1024}')
                    elif echo "$mem_used_str" | grep -q "MiB"; then
                        mem_used_mb=$(echo "$mem_used_str" | sed 's/MiB//' | awk '{printf "%.0f", $1}')
                    elif echo "$mem_used_str" | grep -q "KiB"; then
                        mem_used_mb=$(echo "$mem_used_str" | sed 's/KiB//' | awk '{printf "%.0f", $1/1024}')
                    else
                        # 假设是字节
                        mem_used_mb=$(echo "$mem_used_str" | sed 's/B//' | awk '{printf "%.0f", $1/1024/1024}')
                    fi
                    
                    # 从容器限制获取配额
                    mem_limit_mb=$(echo "$mem_limit" | sed 's/ MB//')
                    mem_available=$((mem_limit_mb - mem_used_mb))
                    mem_usage_percent=$(awk "BEGIN {if($mem_limit_mb>0) printf \"%.1f\", $mem_used_mb*100/$mem_limit_mb; else print \"0\"}")
                    
                    echo -e "  内存配额: ${C_YELLOW}${mem_limit_mb} MB${C_RESET}"
                    echo -e "  已用内存: ${C_YELLOW}${mem_used_mb} MB${C_RESET} (${mem_usage_percent}%)"
                    echo -e "  可用内存: ${C_YELLOW}${mem_available} MB${C_RESET}"
                else
                    echo -e "  内存配额: ${C_YELLOW}${mem_limit}${C_RESET}"
                    echo -e "  内存使用: ${C_RED}无法获取${C_RESET}"
                fi
            else
                # 无限制时，结合容器内和 Docker 的信息
                mem_usage_raw=$(docker stats "$p_container" --no-stream --format "{{.MemUsage}}" 2>/dev/null)
                mem_info=$(docker exec "$p_container" sh -c "cat /proc/meminfo 2>/dev/null | grep -E '^(MemTotal|MemFree|MemAvailable):'" 2>/dev/null)
                
                if [ -n "$mem_usage_raw" ] && [ -n "$mem_info" ]; then
                    # 从 Docker stats 获取实际使用量
                    mem_used_str=$(echo "$mem_usage_raw" | awk -F'/' '{print $1}' | sed 's/[[:space:]]//g')
                    if echo "$mem_used_str" | grep -q "GiB"; then
                        mem_used_mb=$(echo "$mem_used_str" | sed 's/GiB//' | awk '{printf "%.0f", $1*1024}')
                    elif echo "$mem_used_str" | grep -q "MiB"; then
                        mem_used_mb=$(echo "$mem_used_str" | sed 's/MiB//' | awk '{printf "%.0f", $1}')
                    elif echo "$mem_used_str" | grep -q "KiB"; then
                        mem_used_mb=$(echo "$mem_used_str" | sed 's/KiB//' | awk '{printf "%.0f", $1/1024}')
                    else
                        mem_used_mb=$(echo "$mem_used_str" | sed 's/B//' | awk '{printf "%.0f", $1/1024/1024}')
                    fi
                    
                    # 从容器内获取总内存和可用内存
                    mem_total=$(echo "$mem_info" | awk '/MemTotal/ {printf "%.0f", $2/1024}')
                    mem_available=$(echo "$mem_info" | awk '/MemAvailable/ {printf "%.0f", $2/1024}')
                    mem_usage_percent=$(awk "BEGIN {if($mem_total>0) printf \"%.1f\", $mem_used_mb*100/$mem_total; else print \"0\"}")
                    
                    echo -e "  内存配额: ${C_YELLOW}无限制${C_RESET} (系统总内存: ${mem_total} MB)"
                    echo -e "  已用内存: ${C_YELLOW}${mem_used_mb} MB${C_RESET} (${mem_usage_percent}%)"
                    echo -e "  可用内存: ${C_YELLOW}${mem_available} MB${C_RESET}"
                elif [ -n "$mem_info" ]; then
                    # 仅有容器内信息时的备用方案
                    mem_total=$(echo "$mem_info" | awk '/MemTotal/ {printf "%.0f", $2/1024}')
                    mem_free=$(echo "$mem_info" | awk '/MemFree/ {printf "%.0f", $2/1024}')
                    mem_available=$(echo "$mem_info" | awk '/MemAvailable/ {printf "%.0f", $2/1024}')
                    mem_used=$((mem_total - mem_free))
                    mem_usage_percent=$(awk "BEGIN {if($mem_total>0) printf \"%.1f\", $mem_used*100/$mem_total; else print \"0\"}")
                    echo -e "  内存配额: ${C_YELLOW}无限制${C_RESET} (容器内可见: ${mem_total} MB)"
                    echo -e "  已用内存: ${C_YELLOW}${mem_used} MB${C_RESET} (${mem_usage_percent}%)"
                    echo -e "  可用内存: ${C_YELLOW}${mem_available} MB${C_RESET}"
                else
                    echo -e "  内存配额: ${C_YELLOW}无限制${C_RESET}"
                    echo -e "  内存使用: ${C_RED}无法获取${C_RESET}"
                fi
            fi
            
            # 磁盘信息 - 结合容器配额和实际使用情况
            disk_info=$(docker exec "$p_container" sh -c "df -h /root 2>/dev/null | tail -n1" 2>/dev/null)
            if [ -n "$disk_info" ]; then
                # 解析 df 输出获取详细信息
                disk_used=$(echo "$disk_info" | awk '{print $3}')
                disk_available=$(echo "$disk_info" | awk '{print $4}')
                disk_usage_percent=$(echo "$disk_info" | awk '{print $5}' | sed 's/%//')
                
                # 获取容器配额信息
                container_quota=$(jq -r --arg name "$p_container" '.containers[] | select(.name == $name) | .disk_quota' "$STATE_FILE" 2>/dev/null)
                if [ -n "$container_quota" ] && [ "$container_quota" != "null" ]; then
                    # 有配额时显示配额和使用情况
                    quota_mb=$(echo "$container_quota" | sed 's/M$//')
                    echo -e "  存储配额: ${C_YELLOW}${container_quota}${C_RESET}"
                    echo -e "  已用空间: ${C_YELLOW}${disk_used}${C_RESET} (${disk_usage_percent}%)"
                    echo -e "  可用空间: ${C_YELLOW}${disk_available}${C_RESET}"
                    
                    # 显示配额使用进度条
                    if [ -n "$quota_mb" ] && [ "$quota_mb" -gt 0 ]; then
                        # 将已用空间转换为 MB 进行计算
                        if echo "$disk_used" | grep -q "G"; then
                            used_mb=$(echo "$disk_used" | sed 's/G$//' | awk '{printf "%.0f", $1*1024}')
                        elif echo "$disk_used" | grep -q "M"; then
                            used_mb=$(echo "$disk_used" | sed 's/M$//' | awk '{printf "%.0f", $1}')
                        elif echo "$disk_used" | grep -q "K"; then
                            used_mb=$(echo "$disk_used" | sed 's/K$//' | awk '{printf "%.0f", $1/1024}')
                        else
                            used_mb=$(echo "$disk_used" | awk '{printf "%.0f", $1/1024/1024}')
                        fi
                        
                        quota_usage_percent=$(awk "BEGIN {if($quota_mb>0) printf \"%.1f\", $used_mb*100/$quota_mb; else print \"0\"}")
                        echo -e "  配额使用: ${C_CYAN}${quota_usage_percent}%${C_RESET} [$(generate_progress_bar "$quota_usage_percent" 20)]"
                    fi
                else
                    # 无配额时显示基本信息
                    echo -e "  存储配额: ${C_YELLOW}无限制${C_RESET}"
                    echo -e "  已用空间: ${C_YELLOW}${disk_used}${C_RESET} (${disk_usage_percent}%)"
                    echo -e "  可用空间: ${C_YELLOW}${disk_available}${C_RESET}"
                fi
            else
                echo -e "  容器存储: ${C_RED}无法获取${C_RESET}"
            fi       
        
         
        echo -e "${C_GREEN}🌐 网络传输监控:${C_RESET}"
        local current_stats=$(get_network_stats "$p_container")
        local current_rx=$(echo "$current_stats" | cut -d'|' -f1)
        local current_tx=$(echo "$current_stats" | cut -d'|' -f2)
        
        # 检查是否有重置标记文件
        local reset_marker="/tmp/dport_${p_container}_reset_marker"
        if [ -f "$reset_marker" ]; then
            # 重置后首次运行，需要记录当前Docker统计作为基准
            echo "$current_rx|$current_tx" > "/tmp/dport_${p_container}_baseline"
            rm -f "$reset_marker"
            # 重置后的第一次，显示为0
            current_rx=0
            current_tx=0
        elif [ -f "/tmp/dport_${p_container}_baseline" ]; then
            # 从基准值计算实际增量
            local baseline=$(cat "/tmp/dport_${p_container}_baseline")
            local baseline_rx=$(echo "$baseline" | cut -d'|' -f1)
            local baseline_tx=$(echo "$baseline" | cut -d'|' -f2)
            current_rx=$(awk "BEGIN {printf \"%.2f\", $current_rx - $baseline_rx}")
            current_tx=$(awk "BEGIN {printf \"%.2f\", $current_tx - $baseline_tx}")
            # 确保不为负数
            if (( $(echo "$current_rx < 0" | bc -l 2>/dev/null || echo 0) )); then current_rx=0; fi
            if (( $(echo "$current_tx < 0" | bc -l 2>/dev/null || echo 0) )); then current_tx=0; fi
        fi
        
        if (( $(echo "$current_rx < $last_rx" | bc -l 2>/dev/null || echo 0) )); then
            archived_rx=$(awk "BEGIN {print $archived_rx + $last_rx}")
            archived_tx=$(awk "BEGIN {print $archived_tx + $last_tx}")
            last_rx=0; last_tx=0
        fi
        local total_rx=$(awk "BEGIN {printf \"%.2f\", $archived_rx + $current_rx}")
        local total_tx=$(awk "BEGIN {printf \"%.2f\", $archived_tx + $current_tx}")
        local total_traffic_mb=$(awk "BEGIN {print $total_rx + $total_tx}")
        local current_time=$(date +%s); local rx_speed="0"; local tx_speed="0"
        if [ -f "$temp_stats_file" ]; then
            local last_speed_stats=$(cat "$temp_stats_file")
            local last_time=$(echo "$last_speed_stats" | cut -d'|' -f1)
            local prev_rx=$(echo "$last_speed_stats" | cut -d'|' -f2)
            local prev_tx=$(echo "$last_speed_stats" | cut -d'|' -f3)
            local time_diff=$((current_time - last_time))
            if [ "$time_diff" -gt 0 ]; then
                rx_speed=$(awk "BEGIN {printf \"%.2f\", ($current_rx - $prev_rx) * 1024 / $time_diff}")
                tx_speed=$(awk "BEGIN {printf \"%.2f\", ($current_tx - $prev_tx) * 1024 / $time_diff}")
            fi
        fi
        echo "$current_time|$current_rx|$current_tx" > "$temp_stats_file"
        echo -e "  下载速度: ${C_CYAN}${rx_speed%.*} KB/s${C_RESET}"
        echo -e "  上传速度: ${C_CYAN}${tx_speed%.*} KB/s${C_RESET}"
        echo -e "  总下载量: ${C_YELLOW}${total_rx} MB${C_RESET}"
        echo -e "  总上传量: ${C_YELLOW}${total_tx} MB${C_RESET}"
        last_rx=$current_rx; last_tx=$current_tx

        if [ "$p_container" != "dport-nginx-proxy" ]; then
            # 同步更新配额使用量（使用总流量）
            record_traffic_usage "$p_container" "$total_traffic_mb"
            local quota_mb=$(get_container_quota "$p_container")
            if [ "$quota_mb" -gt 0 ]; then
                local quota_gb=$(awk "BEGIN {printf \"%.1f\", $quota_mb/1024}")
                # 直接使用实时监控的总流量数据来显示配额使用情况，确保数据一致性
                local display_usage_gb=$(awk "BEGIN {printf \"%.2f\", $total_traffic_mb/1024}")
                local usage_percent=0
                if (( $(echo "$quota_mb > 0" | bc -l) )); then usage_percent=$(awk "BEGIN {printf \"%.1f\", $total_traffic_mb*100/$quota_mb}"); fi
                echo -e "  月度配额: ${C_YELLOW}${quota_gb} GB${C_RESET} | 已用: ${display_usage_gb} GB (${usage_percent}%)"
                echo -e "  使用情况: [$(generate_progress_bar "$usage_percent" 30)]"
                
                # 检查配额状态并显示
                if [ "$(is_quota_enabled "$p_container")" = "true" ]; then
                    # 应用配额限制检查
                    apply_quota_limit "$p_container" "$total_traffic_mb"
                else
                    echo -e "  配额状态: ${C_YELLOW}配额控制已禁用${C_RESET}"
                fi
            fi
        fi
        
        local dl_limit=$(jq -r --arg name "$p_container" '.containers[] | select(.name == $name) | .download_limit // 0' "$STATE_FILE" 2>/dev/null)
        local ul_limit=$(jq -r --arg name "$p_container" '.containers[] | select(.name == $name) | .upload_limit // 0' "$STATE_FILE" 2>/dev/null)
        if [ "$dl_limit" -gt 0 ]; then echo -e "  下载限制: ${C_RED}${dl_limit} KB/s${C_RESET}"; fi
        if [ "$ul_limit" -gt 0 ]; then echo -e "  上传限制: ${C_RED}${ul_limit} KB/s${C_RESET}"; fi
        
        echo -e "--------------------------------------------------------"
 # 显示容器内进程信息
        echo -e "${C_GREEN}🔍 容器内进程监控 (前5高消耗):${C_RESET}"
        local process_info=$(docker exec "$p_container" ps aux --sort=-%cpu,-%mem 2>/dev/null | head -n 6)
        if [ $? -eq 0 ] && [ -n "$process_info" ]; then
            echo "$process_info" | awk 'NR==1 {printf "  %-8s %-6s %-6s %-60s\n", "USER", "%CPU", "%MEM", "COMMAND"} NR>1 {printf "  %-8s %-6s %-6s %-60s\n", $1, $3, $4, substr($0, index($0,$11))}'
        else
            echo -e "  ${C_YELLOW}⚠️ 无法获取容器内进程信息${C_RESET}"
        fi
        echo -e "${C_CYAN}💡 提示: 按 Ctrl+C 退出监控 | 自动刷新间隔: 8秒${C_RESET}"
        sleep 8
    done
    trap - INT
}

manage_container_quota() {
    local container_name="$1"
    clear; print_header "流量配额管理: ${container_name}"
    init_quota_system
    local quota_mb=$(get_container_quota "$container_name")
    local quota_enabled=$(is_quota_enabled "$container_name")
    local quota_gb=$(awk "BEGIN {printf \"%.1f\", $quota_mb/1024}")
    
    # 获取实时流量数据来显示使用情况，确保数据一致性
    local traffic_state=$(jq --arg name "$container_name" '.[$name] // {archived_rx: 0, archived_tx: 0, last_rx: 0, last_tx: 0}' "$TRAFFIC_STATE_FILE" 2>/dev/null || echo '{"archived_rx": 0, "archived_tx": 0, "last_rx": 0, "last_tx": 0}')
    local archived_rx=$(echo "$traffic_state" | jq -r '.archived_rx')
    local archived_tx=$(echo "$traffic_state" | jq -r '.archived_tx')
    local current_stats=$(get_network_stats "$container_name")
    local current_rx=$(echo "$current_stats" | cut -d'|' -f1)
    local current_tx=$(echo "$current_stats" | cut -d'|' -f2)
    
    # 应用与实时监控相同的重置逻辑
    local reset_marker="/tmp/dport_${container_name}_reset_marker"
    if [ -f "$reset_marker" ]; then
        echo "$current_rx|$current_tx" > "/tmp/dport_${container_name}_baseline"
        rm -f "$reset_marker"
        current_rx=0
        current_tx=0
    elif [ -f "/tmp/dport_${container_name}_baseline" ]; then
        local baseline=$(cat "/tmp/dport_${container_name}_baseline")
        local baseline_rx=$(echo "$baseline" | cut -d'|' -f1)
        local baseline_tx=$(echo "$baseline" | cut -d'|' -f2)
        current_rx=$(awk "BEGIN {printf \"%.2f\", $current_rx - $baseline_rx}")
        current_tx=$(awk "BEGIN {printf \"%.2f\", $current_tx - $baseline_tx}")
        if (( $(echo "$current_rx < 0" | bc -l 2>/dev/null || echo 0) )); then current_rx=0; fi
        if (( $(echo "$current_tx < 0" | bc -l 2>/dev/null || echo 0) )); then current_tx=0; fi
    fi
    
    local total_rx=$(awk "BEGIN {printf \"%.2f\", $archived_rx + $current_rx}")
    local total_tx=$(awk "BEGIN {printf \"%.2f\", $archived_tx + $current_tx}")
    local total_traffic_mb=$(awk "BEGIN {print $total_rx + $total_tx}")
    local usage_gb=$(awk "BEGIN {printf \"%.2f\", $total_traffic_mb/1024}")
    local usage_percent="0.0"
    if [ "$quota_mb" -gt 0 ]; then usage_percent=$(awk "BEGIN {printf \"%.1f\", $total_traffic_mb*100/$quota_mb}"); fi
    echo -e "当前流量配额状态："
    echo -e "  月度配额: ${C_YELLOW}${quota_gb} GB${C_RESET} | 已使用: ${C_YELLOW}${usage_gb} GB${C_RESET} (${usage_percent}%)"
    echo -e "  配额控制: $(if [ "$quota_enabled" = "true" ]; then echo -e "${C_GREEN}已启用${C_RESET}"; else echo -e "${C_YELLOW}已禁用${C_RESET}"; fi)"
    if [ "$quota_mb" -gt 0 ]; then echo -e "  使用情况: [$(generate_progress_bar "$usage_percent" 30)]"; fi
    if [ "$(check_quota_exceeded "$container_name")" = "true" ]; then local limit_speed=$(get_quota_limit_speed); echo -e "  配额状态: ${C_RED}已超额 - 限速 ${limit_speed} KB/s${C_RESET}"; fi
    
    echo -e "\n请选择操作："
    echo " 1. 设置月度流量配额"
    echo " 2. $(if [ "$quota_enabled" = "true" ]; then echo "禁用"; else echo "启用"; fi)流量配额控制"
    echo " 3. 重置当月用量统计"
    echo " 4. 设置超额限速值"
    echo " 5. 返回"
    read -p "请输入选择: " quota_choice
    case $quota_choice in
        1) read -p "请输入月度流量配额 (GB, 0为无限制): " new_quota_gb; if [[ "$new_quota_gb" =~ ^[0-9]+(\.[0-9]+)?$ ]]; then set_container_quota "$container_name" "$new_quota_gb"; else echo -e "${C_RED}❌ 请输入有效的数字${C_RESET}"; fi;;
        2) if [ "$quota_enabled" = "true" ]; then 
            jq --arg name "$container_name" '.containers[$name].enabled = false' "$QUOTA_CONFIG_FILE" > t.json&&mv t.json "$QUOTA_CONFIG_FILE"
            # 禁用配额时，恢复原始带宽限制
            local original_dl=$(jq -r --arg name "$container_name" '.containers[] | select(.name == $name) | .original_download_limit // 0' "$STATE_FILE")
            local original_ul=$(jq -r --arg name "$container_name" '.containers[] | select(.name == $name) | .original_upload_limit // 0' "$STATE_FILE")
            echo "正在恢复原始带宽限制..."
            setup_host_bandwidth_control "$container_name" "$original_dl" "$original_ul"
            echo "已禁用配额控制并恢复正常带宽"
        else 
            jq --arg name "$container_name" '.containers[$name].enabled = true' "$QUOTA_CONFIG_FILE" > t.json&&mv t.json "$QUOTA_CONFIG_FILE"&&echo "已启用配额控制"
        fi;;
        3) read -p "⚠️ 确定要重置当月用量统计吗? (y/N): " confirm; if [[ "$confirm" =~ ^[yY]$ ]]; then 
            echo "正在重置所有流量相关数据..."
            
            # 1. 重置实时监控的流量统计（总下载量、总上传量）- 必须先重置这个
            if [ -f "$TRAFFIC_STATE_FILE" ]; then 
                jq --arg name "$container_name" '.[$name] = {archived_rx: 0, archived_tx: 0, last_rx: 0, last_tx: 0}' "$TRAFFIC_STATE_FILE" > t.json && mv t.json "$TRAFFIC_STATE_FILE"; 
            fi; 
            
            # 2. 重置配额使用统计 - 基于清零后的流量数据
            record_traffic_usage "$container_name" 0; 
            
            # 3. 清除临时统计文件和创建重置标记
            rm -f "/tmp/dport_${container_name}_speed_stats" 2>/dev/null || true
            rm -f "/tmp/dport_${container_name}_baseline" 2>/dev/null || true
            touch "/tmp/dport_${container_name}_reset_marker"
            
            # 4. 恢复原始带宽限制
            local original_dl=$(jq -r --arg name "$container_name" '.containers[] | select(.name == $name) | .original_download_limit // 0' "$STATE_FILE")
            local original_ul=$(jq -r --arg name "$container_name" '.containers[] | select(.name == $name) | .original_upload_limit // 0' "$STATE_FILE")
            echo "正在恢复原始带宽限制..."
            setup_host_bandwidth_control "$container_name" "$original_dl" "$original_ul"
            
            echo "✅ 已重置当月用量统计、清零总流量显示并恢复正常带宽"; 
            echo "📊 重置完成，下次进入监控时将显示全新的流量统计"; 
        fi;;
        4) read -p "请输入超额限速值 (KB/s): " limit_speed; if [[ "$limit_speed" =~ ^[0-9]+$ ]]; then set_quota_limit_speed "$limit_speed"; else echo -e "${C_RED}❌ 请输入有效的数字${C_RESET}"; fi;;
    esac
}

# ========================================================================
# --- 主逻辑执行区 (Main execution logic starts here) ---
# ========================================================================
if [ "$1" == "monitor_direct" ]; then
    if [ -z "$2" ]; then echo -e "${C_RED}❌ 用法: dport monitor <容器名>${C_RESET}"; exit 1; fi
    if ! jq -e --arg name "$2" '.containers[] | select(.name == $name)' "$STATE_FILE" >/dev/null; then echo -e "${C_RED}❌ 错误: 容器 '$2' 未找到。${C_RESET}"; exit 1; fi
    monitor_single_container "$2"
    exit 0
fi

if [ "$(id -u)" -ne 0 ]; then
   echo -e "${C_RED}❌ 错误：此脚本必须以 root 权限运行。${C_RESET}"; echo "请尝试使用 'sudo $0' 或切换到 root 用户。"; exit 1
fi

detect_os_family
check_dependencies
apply_all_saved_limits # [NEW] Restore limits on startup

while true; do
    clear
    print_header "动态端口映射系统 - v34.2-host-tc"
    echo -e " 请选择您要执行的操作:"
    
    if [ -f "$COMPOSE_FILE" ]; then
        echo -e "\n ${C_CYAN}1. 系统扩容${C_RESET}\n   (为现有系统添加新容器)"
        echo -e "\n ${C_CYAN}2. 管理现有系统${C_RESET}\n   (端口管理, 在线更换OS, 查看/修改密码等)"
        echo -e "\n ${C_RED}3. 卸载或重装系统${C_RESET}\n   (安全、彻底地清除所有数据、配置和挂载)"
    else 
        echo -e "\n ${C_CYAN}1. 安装新系统${C_RESET}\n   (首次安装，智能分配资源)"; 
    fi
    echo -e "\n ${C_CYAN}4. 退出控制台${C_RESET}"
    echo "--------------------------------------------------------"
    echo -e "💡 提示: 您也可以直接使用 ${C_YELLOW}'dport <命令>'${C_RESET} 进行快速操作。"
    read -p "请输入您的选择 [1-4]: " main_choice

    case $main_choice in
        1)
            if [ -f "$COMPOSE_FILE" ]; then install_or_add_manager "add"
            else install_or_add_manager "install"; fi
            read -n 1 -s -r -p "按任意键返回主菜单..."
            ;;
        2) 
            if [ ! -f "$COMPOSE_FILE" ]; then echo -e "${C_RED}系统未安装，无法管理。${C_RESET}"; sleep 2; 
            else manage_system; fi 
            ;;
        3) 
            if [ ! -f "$COMPOSE_FILE" ]; then echo -e "${C_RED}系统未安装，无需此操作。${C_RESET}"; sleep 2;
            else
                clear; print_header "卸载或重装系统"
                echo -e " 1. ${C_RED}彻底卸载系统${C_RESET} (删除所有数据和脚本)"
                echo -e " 2. ${C_YELLOW}仅重装系统${C_RESET} (清理组件但保留脚本)"
                echo -e " b. 返回主菜单"
                read -p "请选择操作: " sub_choice
                case $sub_choice in
                    1) uninstall_system "interactive" "full"; exit 0;;
                    2) read -p "此操作将删除所有现有数据并重装，确定吗? (y/N): " confirm_reinstall
                       if [[ "$confirm_reinstall" =~ ^[yY]$ ]]; then install_or_add_manager "install"; else echo -e "${C_YELLOW}重装操作已取消。${C_RESET}"; fi;;
                    *) echo "返回主菜单..." ;;
                esac
                read -n 1 -s -r -p "按任意键返回主菜单..."
            fi
            ;;
        4) 
            echo -e "${C_GREEN}感谢您的使用、耐心与合作，再见！${C_RESET}"
            exit 0 
            ;;
        *) echo -e "${C_RED}无效的选择。${C_RESET}"; sleep 1 ;;
    esac
done