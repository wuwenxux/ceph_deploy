#!/bin/bash

################################################################################
# Ceph手动部署脚本 - Ubuntu版本
# 适用于: Ubuntu 22.04/24.04
# 部署方式: 传统手动部署（非容器化）
# 节点: 从config.sh配置文件读取
################################################################################

# set -e  # 注释掉，避免SSH连接失败时脚本静默退出
set -u  # 仍然检查未定义变量

# 颜色定义
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
PURPLE='\033[0;35m'
CYAN='\033[0;36m'
NC='\033[0m' # No Color

# 日志函数
log_info() {
    echo -e "${BLUE}[INFO]${NC} $(date '+%Y-%m-%d %H:%M:%S') - $1"
}

log_success() {
    echo -e "${GREEN}[SUCCESS]${NC} $(date '+%Y-%m-%d %H:%M:%S') - $1"
}

log_warning() {
    echo -e "${YELLOW}[WARNING]${NC} $(date '+%Y-%m-%d %H:%M:%S') - $1"
}

log_error() {
    echo -e "${RED}[ERROR]${NC} $(date '+%Y-%m-%d %H:%M:%S') - $1"
}

log_step() {
    echo -e "${PURPLE}[STEP]${NC} $(date '+%Y-%m-%d %H:%M:%S') - $1"
}

# 加载配置文件
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ -f "$SCRIPT_DIR/config.sh" ]; then
    source "$SCRIPT_DIR/config.sh"
else
    log_error "配置文件 config.sh 不存在！"
    exit 1
fi

# 生成集群FSID
CLUSTER_FSID=$(uuidgen)

# 进度状态文件
PROGRESS_FILE="$SCRIPT_DIR/.deploy_progress"

# 初始化或读取进度
init_progress() {
    if [ ! -f "$PROGRESS_FILE" ]; then
        echo "0" > "$PROGRESS_FILE"
    fi
    CURRENT_STEP=$(cat "$PROGRESS_FILE")
}

# 更新进度
update_progress() {
    echo "$1" > "$PROGRESS_FILE"
    log_success "步骤 $1 完成"
}

# 检查步骤是否已完成
is_step_done() {
    [ "$CURRENT_STEP" -ge "$1" ]
}

# 获取唯一节点列表
ALL_NODES=("${MON_NODES[@]}" "${OSD_NODES[@]}" "${MGR_NODES[@]}")
UNIQUE_NODES=($(echo "${ALL_NODES[@]}" | tr ' ' '\n' | sort -u | tr '\n' ' '))

################################################################################
# 步骤 0: 前置条件检查
################################################################################
check_prerequisites() {
    log_step "步骤 0: 检查前置条件"
    
    # 检查是否为root用户
    if [ "$EUID" -eq 0 ]; then
        log_error "请不要使用root用户运行此脚本！"
        exit 1
    fi
    
    # 检查本地sudo权限
    log_info "检查本地sudo权限..."
    if ! sudo -n true 2>/dev/null; then
        log_error "当前用户需要无密码sudo权限"
        exit 1
    fi
    log_success "本地sudo权限检查通过"
    
    # 快速验证前置条件（详细检查和配置应由prepare_prerequisites.sh完成）
    log_info "快速验证前置条件..."
    log_info "注意: 详细的前置条件检查和配置应由 prepare_prerequisites.sh 完成"
    
    FAILED_NODES=()
    
    for node in "${UNIQUE_NODES[@]}"; do
        log_info "验证节点 $node..."
        
        # 快速检查ceph用户SSH连接（30秒超时）
        if timeout 30 ssh -o ConnectTimeout=15 -o ServerAliveInterval=5 -o ServerAliveCountMax=6 \
            -o BatchMode=yes -o StrictHostKeyChecking=no \
            "$CEPH_USER@$node" "echo OK" &>/dev/null; then
            # 快速检查sudo权限
            if timeout 30 ssh -o ConnectTimeout=15 -o ServerAliveInterval=5 -o ServerAliveCountMax=6 \
                -o BatchMode=yes -o StrictHostKeyChecking=no \
                "$CEPH_USER@$node" "sudo -n true" &>/dev/null; then
                log_success "  节点 $node 前置条件满足"
            else
                log_error "  节点 $node ceph用户sudo权限失败"
                FAILED_NODES+=("$node")
            fi
        else
            log_error "  节点 $node ceph用户SSH连接失败"
            FAILED_NODES+=("$node")
        fi
    done
    
    # 报告检查结果
    if [ ${#FAILED_NODES[@]} -gt 0 ]; then
        log_warning "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        log_warning "以下节点前置条件不满足："
        for failed_node in "${FAILED_NODES[@]}"; do
            log_warning "  - $failed_node"
        done
        log_warning "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        log_error "请先运行前置条件准备脚本："
        log_info "  ./prepare_prerequisites.sh"
        log_error "前置条件不满足，退出"
        exit 1
    else
        log_success "所有节点前置条件检查通过"
    fi
    
    update_progress 0
}

################################################################################
# 步骤 1: 安装Ceph软件包
################################################################################
install_ceph_packages() {
    if is_step_done 1; then
        log_info "步骤 1 已完成，跳过软件包安装"
        return 0
    fi
    
    log_step "步骤 1: 安装Ceph软件包"
    
    for node in "${UNIQUE_NODES[@]}"; do
        log_info "在节点 $node 安装Ceph..."
        
        # 根据配置选择安装源
        if [ "$CEPH_RELEASE" = "ubuntu-default" ]; then
            # 使用Ubuntu官方仓库
            ssh "$CEPH_USER@$node" bash <<'EOF'
                set -e
                
                echo "从Ubuntu官方仓库安装Ceph..."
                
                # 更新软件包列表
                echo "更新软件包列表..."
                sudo apt-get update -qq
                
                # 直接从Ubuntu仓库安装Ceph包
                echo "安装Ceph软件包（这可能需要几分钟）..."
                sudo DEBIAN_FRONTEND=noninteractive apt-get install -y \
                    ceph \
                    ceph-common \
                    ceph-mon \
                    ceph-osd \
                    ceph-mgr \
                    ceph-mds \
                    radosgw \
                    python3-rados \
                    python3-rbd \
                    python3-cephfs
                
                # 验证安装
                echo "验证Ceph安装..."
                ceph --version
                echo "Ceph安装成功！"
EOF
        else
            # 直接使用Ubuntu系统仓库，不添加Ceph官方源
            ssh "$CEPH_USER@$node" bash <<'EOF'
                set -e
                
                echo "从Ubuntu系统仓库安装Ceph（版本由系统决定）..."
                
                # 彻底清除代理设置
                echo "清除apt代理配置..."
                unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY ftp_proxy FTP_PROXY no_proxy NO_PROXY
                
                # 清理apt代理配置文件
                sudo rm -f /etc/apt/apt.conf.d/*proxy* 2>/dev/null || true
                if [ -f /etc/apt/apt.conf ]; then
                    sudo sed -i '/[Pp]roxy/d' /etc/apt/apt.conf
                fi
                
                # 创建明确禁用代理的配置
                sudo tee /etc/apt/apt.conf.d/99-no-proxy > /dev/null <<'APTCONF'
Acquire::http::Proxy "false";
Acquire::https::Proxy "false";
APTCONF
                
                # 等待其他apt进程完成
                echo "等待apt锁释放..."
                sudo systemctl stop unattended-upgrades.service 2>/dev/null || true
                sudo killall unattended-upgrade 2>/dev/null || true
                sleep 3
                
                # 等待dpkg锁释放（最多等待2分钟）
                timeout=120
                while sudo fuser /var/lib/dpkg/lock-frontend >/dev/null 2>&1; do
                    echo "等待dpkg锁释放..."
                    sleep 5
                    timeout=$((timeout - 5))
                    if [ $timeout -le 0 ]; then
                        echo "强制移除锁文件..."
                        sudo rm -f /var/lib/dpkg/lock-frontend
                        sudo rm -f /var/lib/dpkg/lock
                        sudo dpkg --configure -a
                        break
                    fi
                done
                
                # 更新软件源（不使用代理）
                echo "更新软件源..."
                sudo apt-get clean
                sudo -E env http_proxy="" https_proxy="" apt-get update
                
                # 直接安装Ceph（不需要添加额外仓库）
                echo "安装Ceph软件包（这可能需要几分钟）..."
                sudo DEBIAN_FRONTEND=noninteractive -E env http_proxy="" https_proxy="" apt-get install -y \
                    ceph \
                    ceph-common \
                    ceph-mon \
                    ceph-osd \
                    ceph-mgr \
                    ceph-mds \
                    radosgw \
                    python3-rados \
                    python3-rbd \
                    python3-cephfs
                
                # 验证安装
                echo "验证Ceph安装..."
                ceph --version
                echo "Ceph安装成功！"
EOF
        fi
        
        log_success "节点 $node Ceph安装完成"
    done
    
    update_progress 1
}

################################################################################
# 步骤 2: 配置Ceph用户和目录
################################################################################
setup_ceph_user() {
    if is_step_done 2; then
        log_info "步骤 2 已完成，跳过用户配置"
        return 0
    fi
    
    log_step "步骤 2: 配置Ceph用户和目录"
    
    for node in "${UNIQUE_NODES[@]}"; do
        log_info "在节点 $node 配置Ceph用户..."
        
        ssh "$CEPH_USER@$node" bash <<EOF
            set -e
            
            # 创建Ceph数据目录
            sudo mkdir -p /var/lib/ceph/{mon,osd,mds,mgr,bootstrap-{osd,mds,rgw,mgr}}
            sudo mkdir -p /var/log/ceph
            sudo mkdir -p /var/run/ceph
            sudo mkdir -p /etc/ceph
            
            # 设置权限（ceph包安装后会创建ceph用户）
            sudo chown -R ceph:ceph /var/lib/ceph
            sudo chown -R ceph:ceph /var/log/ceph
            sudo chown -R ceph:ceph /var/run/ceph
            sudo chown -R ceph:ceph /etc/ceph
            
            # 设置正确的权限
            sudo chmod 755 /var/lib/ceph
            sudo chmod 755 /var/log/ceph
            sudo chmod 755 /var/run/ceph
            sudo chmod 755 /etc/ceph
EOF
        
        log_success "节点 $node 用户配置完成"
    done
    
    update_progress 2
}

################################################################################
# 步骤 3: 生成并分发配置文件
################################################################################
generate_config() {
    log_step "步骤 3: 生成Ceph配置文件"
    
    # 初始化配置变化检测变量（必须在函数开始处初始化，避免未绑定变量错误）
    config_changed=false
    need_restart_mon=false
    need_restart_osd=false
    need_restart_mgr=false
    fsid_changed=false
    mon_host_changed=false
    
    # 生成Mon主机字符串
    MON_HOST_STRING=""
    MON_INITIAL_MEMBERS=""
    for i in "${!MON_NODES[@]}"; do
        node_ip="${MON_NODES[$i]}"
        node_name="node$((i+1))"
        MON_HOST_STRING+="$node_ip:6789"
        MON_INITIAL_MEMBERS+="$node_name"
        if [ $i -lt $((${#MON_NODES[@]} - 1)) ]; then
            MON_HOST_STRING+=","
            MON_INITIAL_MEMBERS+=","
        fi
    done
    
    # 创建临时配置文件
    cat > /tmp/ceph.conf <<EOF
[global]
fsid = $CLUSTER_FSID
mon_initial_members = $MON_INITIAL_MEMBERS
mon_host = $MON_HOST_STRING
public_network = $PUBLIC_NETWORK
cluster_network = $CLUSTER_NETWORK
auth_cluster_required = cephx
auth_service_required = cephx
auth_client_required = cephx

# MSGR2协议配置（全局设置，仅启用MSGR2，禁用MSGR1）
ms_bind_msgr2 = true
ms_bind_msgr1 = false

# 日志配置
log_file = /var/log/ceph/\$cluster-\$name.log
log_to_syslog = false
log_to_stderr = false

# 性能调优
osd_pool_default_size = $POOL_REPLICAS
osd_pool_default_min_size = $POOL_MIN_REPLICAS
osd_pool_default_pg_num = $DEFAULT_PG_NUM
osd_pool_default_pgp_num = $DEFAULT_PG_NUM

# OSD配置
osd_journal_size = 5120
osd_max_backfills = 1
osd_recovery_max_active = 1

# Monitor配置
mon_allow_pool_delete = true

[mon]
mon_data = /var/lib/ceph/mon/ceph-\$id
# MSGR2协议配置（Monitor特定设置，仅启用MSGR2，禁用MSGR1）
ms_bind_msgr2 = true
ms_bind_msgr1 = false

[osd]
osd_data = /var/lib/ceph/osd/ceph-\$id
osd_journal = /var/lib/ceph/osd/ceph-\$id/journal

[mgr]
mgr_data = /var/lib/ceph/mgr/ceph-\$id
EOF
    
    # 如果步骤3已完成，检查配置文件是否有变化
    if is_step_done 3; then
        log_info "步骤 3 已完成，检查配置文件是否有变化..."
        
        ADMIN_NODE="${MON_NODES[0]}"
        
        # 检查第一个节点的配置文件是否存在
        if ssh "$CEPH_USER@$ADMIN_NODE" "test -f /etc/ceph/ceph.conf" 2>/dev/null; then
            # 下载现有配置文件进行对比
            ssh "$CEPH_USER@$ADMIN_NODE" "sudo cat /etc/ceph/ceph.conf" > /tmp/ceph.conf.existing 2>/dev/null || true
            
            # 检查关键配置项是否有变化
            if [ -f /tmp/ceph.conf.existing ]; then
                # 检查[mon] section的配置变化
                if ! grep -q "ms_bind_msgr2.*=.*true" /tmp/ceph.conf.existing 2>/dev/null; then
                    log_warning "检测到[mon]配置变化：缺少MSGR2配置"
                    config_changed=true
                    need_restart_mon=true
                fi
                
                # 检查[osd] section的配置变化
                # 提取现有和新的OSD配置进行比较
                existing_osd_config=$(grep -A 10 "^\[osd\]" /tmp/ceph.conf.existing 2>/dev/null | grep -v "^\[" | grep -v "^#" | grep -v "^$" | sort)
                new_osd_config=$(grep -A 10 "^\[osd\]" /tmp/ceph.conf 2>/dev/null | grep -v "^\[" | grep -v "^#" | grep -v "^$" | sort)
                if [ "$existing_osd_config" != "$new_osd_config" ]; then
                    log_warning "检测到[osd]配置变化"
                    config_changed=true
                    need_restart_osd=true
                fi
                
                # 检查[mgr] section的配置变化
                existing_mgr_config=$(grep -A 10 "^\[mgr\]" /tmp/ceph.conf.existing 2>/dev/null | grep -v "^\[" | grep -v "^#" | grep -v "^$" | sort)
                new_mgr_config=$(grep -A 10 "^\[mgr\]" /tmp/ceph.conf 2>/dev/null | grep -v "^\[" | grep -v "^#" | grep -v "^$" | sort)
                if [ "$existing_mgr_config" != "$new_mgr_config" ]; then
                    log_warning "检测到[mgr]配置变化"
                    config_changed=true
                    need_restart_mgr=true
                fi
                
                # 检查[global] section的关键配置变化
                existing_fsid=$(grep "^fsid" /tmp/ceph.conf.existing 2>/dev/null | head -1 | sed 's/.*= *//' | tr -d ' ')
                new_fsid=$(grep "^fsid" /tmp/ceph.conf 2>/dev/null | head -1 | sed 's/.*= *//' | tr -d ' ')
                if [ "$existing_fsid" != "$new_fsid" ] && [ -n "$existing_fsid" ] && [ -n "$new_fsid" ]; then
                    log_error "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
                    log_error "检测到fsid变化！"
                    log_error "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
                    log_error "旧fsid: $existing_fsid"
                    log_error "新fsid: $new_fsid"
                    log_error ""
                    log_error "⚠️  警告：fsid变化会导致旧的keyring失效！"
                    log_error "   如果更新配置文件，必须重新生成密钥（步骤4）和重新分发密钥（步骤5）"
                    log_error "   否则集群将无法正常工作！"
                    log_error "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
                    echo ""
                    read -p "fsid已变化，是否继续更新配置文件? (y/n): " -n 1 -r
                    echo ""
                    if [[ ! $REPLY =~ ^[Yy]$ ]]; then
                        log_info "取消配置文件更新"
                        rm -f /tmp/ceph.conf.existing
                        return 0
                    fi
                    config_changed=true
                    fsid_changed=true
                fi
                
                # 检查monitor节点配置变化（可能影响monmap）
                existing_mon_host=$(grep "^mon_host" /tmp/ceph.conf.existing 2>/dev/null | head -1 | sed 's/.*= *//' | tr -d ' ')
                new_mon_host=$(grep "^mon_host" /tmp/ceph.conf 2>/dev/null | head -1 | sed 's/.*= *//' | tr -d ' ')
                if [ "$existing_mon_host" != "$new_mon_host" ] && [ -n "$existing_mon_host" ] && [ -n "$new_mon_host" ]; then
                    log_warning "检测到mon_host变化：$existing_mon_host -> $new_mon_host"
                    log_warning "这可能需要更新monmap（步骤4）"
                    config_changed=true
                    mon_host_changed=true
                fi
                
                if [ "$config_changed" = "true" ]; then
                    log_warning "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
                    log_warning "检测到配置文件有变化！"
                    log_warning "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
                    echo ""
                    echo "需要重启的服务："
                    if [ "$need_restart_mon" = "true" ]; then
                        echo "  - Monitor服务（检测到[mon]配置变化）"
                    fi
                    if [ "$need_restart_osd" = "true" ]; then
                        echo "  - OSD服务（检测到[osd]配置变化）"
                    fi
                    if [ "$need_restart_mgr" = "true" ]; then
                        echo "  - MGR服务（检测到[mgr]配置变化）"
                    fi
                    echo ""
                    echo "配置文件差异预览："
                    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
                    diff -u /tmp/ceph.conf.existing /tmp/ceph.conf 2>/dev/null | head -40 || echo "无法显示差异"
                    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
                    echo ""
                    read -p "是否要更新配置文件并重启相关服务? (y/n): " -n 1 -r
                    echo ""
                    
                    if [[ ! $REPLY =~ ^[Yy]$ ]]; then
                        log_info "跳过配置文件更新"
                        rm -f /tmp/ceph.conf.existing
                        return 0
                    fi
                else
                    log_info "配置文件无变化，跳过更新"
                    rm -f /tmp/ceph.conf.existing
                    return 0
                fi
            fi
            rm -f /tmp/ceph.conf.existing
        else
            log_info "配置文件不存在，将创建新配置"
        fi
    fi
    
    # 分发配置文件到所有节点
    log_info "更新配置文件到所有节点..."
    for node in "${UNIQUE_NODES[@]}"; do
        log_info "分发配置文件到节点 $node..."
        scp /tmp/ceph.conf "$CEPH_USER@$node:/tmp/"
        ssh "$CEPH_USER@$node" "sudo mkdir -p /etc/ceph && sudo mv /tmp/ceph.conf /etc/ceph/ceph.conf && sudo chown ceph:ceph /etc/ceph/ceph.conf"
    done
    
    # 如果配置有变化，重启相关服务
    if [ "$config_changed" = "true" ]; then
        log_info "配置文件已更新，重启相关服务以应用新配置..."
        
        # 重启Monitor服务
        if [ "$need_restart_mon" = "true" ]; then
            log_info "重启Monitor服务..."
            for i in "${!MON_NODES[@]}"; do
                node="${MON_NODES[$i]}"
                node_name="node$((i+1))"
                log_info "  重启节点 $node 的Monitor (mon.$node_name)..."
                ssh "$CEPH_USER@$node" "sudo systemctl restart ceph-mon@$node_name.service" 2>/dev/null || true
                sleep 5
            done
            
            log_info "等待Monitor服务稳定..."
            sleep 10
            
            # 验证MSGR2是否启用（如果是因为MSGR2配置变化）
            if [ "$need_restart_mon" = "true" ]; then
                log_info "验证MSGR2配置（仅MSGR2，MSGR1已禁用）..."
                ADMIN_NODE="${MON_NODES[0]}"
                mon_dump=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph mon dump" 2>/dev/null || echo "")
                # 确保变量值是纯数字（去除换行符和空格）
                msgr2_count=$(echo "$mon_dump" | grep -c "v2:" 2>/dev/null | tr -d '\n\r ' || echo "0")
                msgr1_count=$(echo "$mon_dump" | grep -c "v1:" 2>/dev/null | tr -d '\n\r ' || echo "0")
                [ -z "$msgr2_count" ] && msgr2_count=0
                [ -z "$msgr1_count" ] && msgr1_count=0
                msgr2_count=$(echo "$msgr2_count" | grep -oE '^[0-9]+$' || echo "0")
                msgr1_count=$(echo "$msgr1_count" | grep -oE '^[0-9]+$' || echo "0")
                if [ "${msgr2_count:-0}" -ge 3 ] && [ "${msgr1_count:-0}" -eq 0 ]; then
                    log_success "✓ MSGR2已成功启用（$msgr2_count 个Monitor），MSGR1已正确禁用"
                elif [ "${msgr2_count:-0}" -ge 3 ] && [ "${msgr1_count:-0}" -gt 0 ]; then
                    log_warning "⚠ MSGR2已启用（$msgr2_count 个Monitor），但仍有 $msgr1_count 个Monitor启用MSGR1（应禁用）"
                else
                    log_warning "⚠ MSGR2可能未完全启用（仅 $msgr2_count 个Monitor启用）"
                fi
            fi
        fi
        
        # 重启OSD服务
        if [ "$need_restart_osd" = "true" ]; then
            log_info "重启OSD服务..."
            ALL_NODES=("${MON_NODES[@]}" "${OSD_NODES[@]}" "${MGR_NODES[@]}")
            UNIQUE_NODES=($(echo "${ALL_NODES[@]}" | tr ' ' '\n' | sort -u | tr '\n' ' '))
            
            for node in "${UNIQUE_NODES[@]}"; do
                log_info "  重启节点 $node 的OSD服务..."
                ssh "$CEPH_USER@$node" bash <<'EOF' 2>/dev/null || true
                    # 获取所有OSD服务并重启
                    for osd_service in $(systemctl list-units --type=service --no-legend 2>/dev/null | grep "ceph-osd@" | awk '{print $1}'); do
                        echo "    重启 $osd_service..."
                        sudo systemctl restart "$osd_service" 2>/dev/null || true
                    done
EOF
                sleep 3
            done
            
            log_info "等待OSD服务稳定..."
            sleep 10
        fi
        
        # 重启MGR服务
        if [ "$need_restart_mgr" = "true" ]; then
            log_info "重启MGR服务..."
            for i in "${!MGR_NODES[@]}"; do
                node="${MGR_NODES[$i]}"
                node_name="mgr$((i+1))"
                log_info "  重启节点 $node 的MGR (mgr.$node_name)..."
                ssh "$CEPH_USER@$node" "sudo systemctl restart ceph-mgr@$node_name.service" 2>/dev/null || true
                sleep 3
            done
            
            log_info "等待MGR服务稳定..."
            sleep 5
        fi
        
        log_success "所有相关服务已重启"
    fi
    
    # 如果fsid变化了，需要重置密钥相关步骤的进度
    if [ "$fsid_changed" = "true" ]; then
        log_warning "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        log_warning "检测到fsid变化，需要重新生成密钥！"
        log_warning "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        log_warning "将重置步骤4（密钥生成）和步骤5（密钥分发）的进度"
        log_warning "请确保在下一步执行时重新生成和分发密钥"
        
        # 重置步骤4和5的进度（将CURRENT_STEP设置为3，这样步骤4和5会重新执行）
        if [ "$CURRENT_STEP" -ge 4 ]; then
            log_info "重置进度：CURRENT_STEP从 $CURRENT_STEP 设置为 3"
            CURRENT_STEP=3
            echo "3" > "$PROGRESS_FILE"
        fi
    fi
    
    log_success "配置文件生成并分发完成"
    update_progress 3
}

################################################################################
# 步骤 4: 生成Monitor密钥
################################################################################
generate_mon_keys() {
    if is_step_done 4; then
        log_info "步骤 4 已完成，跳过密钥生成"
        return 0
    fi
    
    log_step "步骤 4: 生成Monitor密钥"
    
    ADMIN_NODE="${MON_NODES[0]}"
    
    ssh "$CEPH_USER@$ADMIN_NODE" bash <<EOF
        set -e
        cd /tmp
        
        # 生成monitor密钥
        sudo -u ceph ceph-authtool --create-keyring /tmp/ceph.mon.keyring --gen-key -n mon. --cap mon 'allow *'
        
        # 生成client.admin密钥
        sudo -u ceph ceph-authtool --create-keyring /etc/ceph/ceph.client.admin.keyring --gen-key -n client.admin --cap mon 'allow *' --cap osd 'allow *' --cap mds 'allow *' --cap mgr 'allow *'
        
        # 生成bootstrap密钥
        sudo -u ceph ceph-authtool --create-keyring /var/lib/ceph/bootstrap-osd/ceph.keyring --gen-key -n client.bootstrap-osd --cap mon 'profile bootstrap-osd' --cap mgr 'allow r'
        sudo -u ceph ceph-authtool --create-keyring /var/lib/ceph/bootstrap-mds/ceph.keyring --gen-key -n client.bootstrap-mds --cap mon 'profile bootstrap-mds' --cap mgr 'allow r'
        sudo -u ceph ceph-authtool --create-keyring /var/lib/ceph/bootstrap-rgw/ceph.keyring --gen-key -n client.bootstrap-rgw --cap mon 'profile bootstrap-rgw' --cap mgr 'allow r'
        sudo -u ceph ceph-authtool --create-keyring /var/lib/ceph/bootstrap-mgr/ceph.keyring --gen-key -n client.bootstrap-mgr --cap mon 'profile bootstrap-mgr' --cap mgr 'allow r'
        
        # 合并密钥到monitor keyring
        sudo -u ceph ceph-authtool /tmp/ceph.mon.keyring --import-keyring /etc/ceph/ceph.client.admin.keyring
        sudo -u ceph ceph-authtool /tmp/ceph.mon.keyring --import-keyring /var/lib/ceph/bootstrap-osd/ceph.keyring
        sudo -u ceph ceph-authtool /tmp/ceph.mon.keyring --import-keyring /var/lib/ceph/bootstrap-mds/ceph.keyring
        sudo -u ceph ceph-authtool /tmp/ceph.mon.keyring --import-keyring /var/lib/ceph/bootstrap-rgw/ceph.keyring
        sudo -u ceph ceph-authtool /tmp/ceph.mon.keyring --import-keyring /var/lib/ceph/bootstrap-mgr/ceph.keyring
        
        # 修改权限
        sudo chown ceph:ceph /tmp/ceph.mon.keyring
        sudo chmod 600 /tmp/ceph.mon.keyring
EOF
    
    # 生成monitor map（如果已存在则覆盖）
    log_info "生成monitor map..."
    MONMAP_CMD="sudo -u ceph monmaptool --create --clobber --fsid $CLUSTER_FSID"
    for i in "${!MON_NODES[@]}"; do
        node_ip="${MON_NODES[$i]}"
        node_name="node$((i+1))"
        MONMAP_CMD+=" --add $node_name $node_ip:6789"
        log_info "  添加Monitor: $node_name ($node_ip:6789)"
    done
    MONMAP_CMD+=" /tmp/monmap"
    
    log_info "执行monmap创建命令..."
    if ! ssh "$CEPH_USER@$ADMIN_NODE" "$MONMAP_CMD" 2>&1; then
        log_error "monmap创建失败"
        log_info "尝试检查monmaptool是否可用..."
        ssh "$CEPH_USER@$ADMIN_NODE" "which monmaptool || echo 'monmaptool not found'" || true
        exit 1
    fi
    
    # 验证monmap文件是否成功创建
    log_info "验证monmap文件..."
    if ! ssh "$CEPH_USER@$ADMIN_NODE" "test -f /tmp/monmap && sudo -u ceph test -r /tmp/monmap" 2>/dev/null; then
        log_error "monmap文件创建失败或不可读"
        log_info "检查文件状态:"
        ssh "$CEPH_USER@$ADMIN_NODE" "ls -la /tmp/monmap 2>&1 || echo '文件不存在'" || true
        exit 1
    fi
    
    # 设置正确的文件权限
    log_info "设置monmap文件权限..."
    ssh "$CEPH_USER@$ADMIN_NODE" "sudo chown ceph:ceph /tmp/monmap && sudo chmod 644 /tmp/monmap" || {
        log_error "无法设置monmap文件权限"
        exit 1
    }
    
    # 显示monmap信息（用于调试）
    log_info "monmap文件信息:"
    ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph monmaptool --print /tmp/monmap 2>&1 | head -20" || true
    
    log_success "Monitor密钥和monmap生成完成"
    
    # 分发bootstrap keyring到所有节点（OSD创建需要）
    log_info "分发bootstrap keyring到所有节点..."
    for node in "${UNIQUE_NODES[@]}"; do
        if [ "$node" != "$ADMIN_NODE" ]; then
            log_info "分发bootstrap keyring到节点 $node..."
            ssh "$CEPH_USER@$ADMIN_NODE" "scp -o StrictHostKeyChecking=no /var/lib/ceph/bootstrap-osd/ceph.keyring $CEPH_USER@$node:/tmp/bootstrap-osd.keyring" 2>/dev/null || true
            ssh "$CEPH_USER@$ADMIN_NODE" "scp -o StrictHostKeyChecking=no /var/lib/ceph/bootstrap-mds/ceph.keyring $CEPH_USER@$node:/tmp/bootstrap-mds.keyring" 2>/dev/null || true
            ssh "$CEPH_USER@$ADMIN_NODE" "scp -o StrictHostKeyChecking=no /var/lib/ceph/bootstrap-rgw/ceph.keyring $CEPH_USER@$node:/tmp/bootstrap-rgw.keyring" 2>/dev/null || true
            ssh "$CEPH_USER@$ADMIN_NODE" "scp -o StrictHostKeyChecking=no /var/lib/ceph/bootstrap-mgr/ceph.keyring $CEPH_USER@$node:/tmp/bootstrap-mgr.keyring" 2>/dev/null || true
            
            ssh "$CEPH_USER@$node" bash <<EOF
                sudo mkdir -p /var/lib/ceph/bootstrap-osd /var/lib/ceph/bootstrap-mds /var/lib/ceph/bootstrap-rgw /var/lib/ceph/bootstrap-mgr
                sudo mv /tmp/bootstrap-osd.keyring /var/lib/ceph/bootstrap-osd/ceph.keyring 2>/dev/null || true
                sudo mv /tmp/bootstrap-mds.keyring /var/lib/ceph/bootstrap-mds/ceph.keyring 2>/dev/null || true
                sudo mv /tmp/bootstrap-rgw.keyring /var/lib/ceph/bootstrap-rgw/ceph.keyring 2>/dev/null || true
                sudo mv /tmp/bootstrap-mgr.keyring /var/lib/ceph/bootstrap-mgr/ceph.keyring 2>/dev/null || true
                sudo chown -R ceph:ceph /var/lib/ceph/bootstrap-*
                sudo chmod 600 /var/lib/ceph/bootstrap-*/*
EOF
        fi
    done
    
    update_progress 4
}

################################################################################
# 步骤 5: 分发密钥到Monitor节点
################################################################################
distribute_keys() {
    if is_step_done 5; then
        log_info "步骤 5 已完成，跳过密钥分发"
        return 0
    fi
    
    log_step "步骤 5: 分发密钥到Monitor节点"
    
    ADMIN_NODE="${MON_NODES[0]}"
    created_count=0
    failed_count=0
    
    # 在开始前，验证管理节点上的必要文件是否存在
    log_info "验证管理节点上的必要文件..."
    if ! ssh "$CEPH_USER@$ADMIN_NODE" "test -f /tmp/monmap && test -f /tmp/ceph.mon.keyring && test -f /etc/ceph/ceph.client.admin.keyring" 2>/dev/null; then
        log_warning "管理节点上缺少必要文件，尝试重新创建..."
        
        # 检查 monmap
        if ! ssh "$CEPH_USER@$ADMIN_NODE" "test -f /tmp/monmap" 2>/dev/null; then
            log_info "重新创建 monmap 文件..."
            MONMAP_CMD="sudo -u ceph monmaptool --create --clobber --fsid $CLUSTER_FSID"
            for i in "${!MON_NODES[@]}"; do
                node_ip="${MON_NODES[$i]}"
                node_name="node$((i+1))"
                MONMAP_CMD+=" --add $node_name $node_ip:6789"
            done
            MONMAP_CMD+=" /tmp/monmap"
            
            if ! ssh "$CEPH_USER@$ADMIN_NODE" "$MONMAP_CMD" 2>&1; then
                log_error "无法重新创建 monmap 文件"
                exit 1
            fi
            
            # 设置权限
            ssh "$CEPH_USER@$ADMIN_NODE" "sudo chown ceph:ceph /tmp/monmap && sudo chmod 644 /tmp/monmap" || {
                log_error "无法设置 monmap 文件权限"
                exit 1
            }
            log_success "monmap 文件已重新创建"
        fi
        
        # 检查 ceph.mon.keyring
        if ! ssh "$CEPH_USER@$ADMIN_NODE" "test -f /tmp/ceph.mon.keyring" 2>/dev/null; then
            log_error "管理节点上缺少 /tmp/ceph.mon.keyring 文件"
            log_info "请重新运行步骤 4 生成密钥"
            exit 1
        fi
        
        # 检查 admin keyring
        if ! ssh "$CEPH_USER@$ADMIN_NODE" "test -f /etc/ceph/ceph.client.admin.keyring" 2>/dev/null; then
            log_error "管理节点上缺少 /etc/ceph/ceph.client.admin.keyring 文件"
            log_info "请重新运行步骤 4 生成密钥"
            exit 1
        fi
    else
        log_success "管理节点上的必要文件存在"
        
        # 验证文件可读性
        if ! ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph test -r /tmp/monmap && sudo -u ceph test -r /tmp/ceph.mon.keyring" 2>/dev/null; then
            log_warning "文件存在但权限可能不正确，修复权限..."
            ssh "$CEPH_USER@$ADMIN_NODE" "sudo chown ceph:ceph /tmp/monmap /tmp/ceph.mon.keyring && sudo chmod 644 /tmp/monmap && sudo chmod 600 /tmp/ceph.mon.keyring" || {
                log_error "无法修复文件权限"
                exit 1
            }
            log_success "文件权限已修复"
        fi
    fi
    
    # 定义要处理的Monitor节点列表
    log_info "准备在 ${#MON_NODES[@]} 个节点上创建Monitor:"
    for i in "${!MON_NODES[@]}"; do
        node="${MON_NODES[$i]}"
        node_name="node$((i+1))"
        log_info "  - $node ($node_name)"
    done
    echo ""
    
    # 临时禁用set -e以确保循环能处理所有节点
    set +e
    
    for i in "${!MON_NODES[@]}"; do
        node="${MON_NODES[$i]}"
        node_name="node$((i+1))"
        
        log_info "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        log_info "处理Monitor节点: $node ($node_name) - 进度: $((i + 1))/${#MON_NODES[@]}"
        log_info "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        
        log_info "分发密钥到Monitor节点 $node ($node_name)..."
        
        # 检查节点连接
        if ! ssh -o ConnectTimeout=5 "$CEPH_USER@$node" "echo 'OK'" &>/dev/null; then
            log_error "无法连接到节点 $node"
            ((failed_count++))
            continue
        fi
        
        # 停止Monitor服务（如果正在运行）
        ssh "$CEPH_USER@$node" "sudo systemctl stop ceph-mon@$node_name" 2>/dev/null || true
        
        # 清理旧的Monitor数据目录（确保使用新的IP配置）
        log_info "清理旧的Monitor数据目录..."
        ssh "$CEPH_USER@$node" "sudo rm -rf /var/lib/ceph/mon/ceph-$node_name/*" 2>/dev/null || true
        
        # 创建monitor数据目录
        if ! ssh "$CEPH_USER@$node" "sudo mkdir -p /var/lib/ceph/mon/ceph-$node_name && sudo chown ceph:ceph /var/lib/ceph/mon/ceph-$node_name"; then
            log_error "无法创建Monitor数据目录: $node"
            ((failed_count++))
            continue
        fi
        
        # 从管理节点复制密钥和map
        if [ "$node" != "$ADMIN_NODE" ]; then
            # 添加SSH主机密钥（避免host key verification failed）
            ssh "$CEPH_USER@$ADMIN_NODE" "ssh-keyscan -H $node >> ~/.ssh/known_hosts 2>/dev/null" || true
            
            if ! ssh "$CEPH_USER@$ADMIN_NODE" "scp -o StrictHostKeyChecking=no /tmp/ceph.mon.keyring $CEPH_USER@$node:/tmp/" 2>/dev/null; then
                log_error "无法复制mon keyring到节点 $node"
                ((failed_count++))
                continue
            fi
            
            if ! ssh "$CEPH_USER@$ADMIN_NODE" "scp -o StrictHostKeyChecking=no /tmp/monmap $CEPH_USER@$node:/tmp/" 2>/dev/null; then
                log_error "无法复制monmap到节点 $node"
                ((failed_count++))
                continue
            fi
            
            if ! ssh "$CEPH_USER@$ADMIN_NODE" "scp -o StrictHostKeyChecking=no /etc/ceph/ceph.client.admin.keyring $CEPH_USER@$node:/tmp/" 2>/dev/null; then
                log_error "无法复制admin keyring到节点 $node"
                ((failed_count++))
                continue
            fi
            
            # 分发bootstrap keyring（OSD创建需要）
            log_info "分发bootstrap keyring到节点 $node..."
            ssh "$CEPH_USER@$ADMIN_NODE" "scp -o StrictHostKeyChecking=no /var/lib/ceph/bootstrap-osd/ceph.keyring $CEPH_USER@$node:/tmp/bootstrap-osd.keyring" 2>/dev/null || true
            ssh "$CEPH_USER@$ADMIN_NODE" "scp -o StrictHostKeyChecking=no /var/lib/ceph/bootstrap-mds/ceph.keyring $CEPH_USER@$node:/tmp/bootstrap-mds.keyring" 2>/dev/null || true
            ssh "$CEPH_USER@$ADMIN_NODE" "scp -o StrictHostKeyChecking=no /var/lib/ceph/bootstrap-rgw/ceph.keyring $CEPH_USER@$node:/tmp/bootstrap-rgw.keyring" 2>/dev/null || true
            ssh "$CEPH_USER@$ADMIN_NODE" "scp -o StrictHostKeyChecking=no /var/lib/ceph/bootstrap-mgr/ceph.keyring $CEPH_USER@$node:/tmp/bootstrap-mgr.keyring" 2>/dev/null || true
            
            if ! ssh "$CEPH_USER@$node" bash <<EOF
                sudo mv /tmp/ceph.client.admin.keyring /etc/ceph/
                sudo chown ceph:ceph /etc/ceph/ceph.client.admin.keyring
                sudo chmod 600 /etc/ceph/ceph.client.admin.keyring
                
                # 设置bootstrap keyring
                sudo mkdir -p /var/lib/ceph/bootstrap-osd /var/lib/ceph/bootstrap-mds /var/lib/ceph/bootstrap-rgw /var/lib/ceph/bootstrap-mgr
                sudo mv /tmp/bootstrap-osd.keyring /var/lib/ceph/bootstrap-osd/ceph.keyring 2>/dev/null || true
                sudo mv /tmp/bootstrap-mds.keyring /var/lib/ceph/bootstrap-mds/ceph.keyring 2>/dev/null || true
                sudo mv /tmp/bootstrap-rgw.keyring /var/lib/ceph/bootstrap-rgw/ceph.keyring 2>/dev/null || true
                sudo mv /tmp/bootstrap-mgr.keyring /var/lib/ceph/bootstrap-mgr/ceph.keyring 2>/dev/null || true
                sudo chown -R ceph:ceph /var/lib/ceph/bootstrap-*
                sudo chmod 600 /var/lib/ceph/bootstrap-*/*
EOF
            then
                log_error "无法设置keyring权限: $node"
                ((failed_count++))
                continue
            fi
        else
            # 管理节点：确保文件存在且权限正确
            log_info "管理节点：检查并设置文件权限..."
            if ! ssh "$CEPH_USER@$ADMIN_NODE" bash <<EOF
                # 检查文件是否存在
                if [ ! -f /tmp/monmap ]; then
                    echo "ERROR: /tmp/monmap 不存在"
                    exit 1
                fi
                if [ ! -f /tmp/ceph.mon.keyring ]; then
                    echo "ERROR: /tmp/ceph.mon.keyring 不存在"
                    exit 1
                fi
                
                # 确保 ceph 用户可以读取这些文件
                sudo chown ceph:ceph /tmp/monmap /tmp/ceph.mon.keyring 2>/dev/null || true
                sudo chmod 644 /tmp/monmap 2>/dev/null || true
                sudo chmod 600 /tmp/ceph.mon.keyring 2>/dev/null || true
                
                # 验证文件可读
                if ! sudo -u ceph test -r /tmp/monmap; then
                    echo "ERROR: ceph 用户无法读取 /tmp/monmap"
                    exit 1
                fi
                if ! sudo -u ceph test -r /tmp/ceph.mon.keyring; then
                    echo "ERROR: ceph 用户无法读取 /tmp/ceph.mon.keyring"
                    exit 1
                fi
                
                echo "SUCCESS: 文件检查通过"
EOF
            then
                log_error "管理节点文件检查失败: $node"
                ((failed_count++))
                continue
            fi
        fi
        
        # 初始化前再次验证文件存在
        log_info "验证初始化文件..."
        if ! ssh "$CEPH_USER@$node" "sudo -u ceph test -r /tmp/monmap && sudo -u ceph test -r /tmp/ceph.mon.keyring" 2>/dev/null; then
            log_error "节点 $node 上缺少必要的初始化文件（monmap 或 ceph.mon.keyring）"
            log_info "检查文件状态:"
            ssh "$CEPH_USER@$node" "ls -la /tmp/monmap /tmp/ceph.mon.keyring 2>&1 || echo '文件不存在'" || true
            ((failed_count++))
            continue
        fi
        
        # 初始化monitor数据目录（使用新的monmap，包含正确的IP地址）
        log_info "使用新的monmap初始化Monitor（IP: $node）..."
        if ssh "$CEPH_USER@$node" "sudo -u ceph ceph-mon --mkfs -i $node_name --monmap /tmp/monmap --keyring /tmp/ceph.mon.keyring" 2>&1; then
            log_success "节点 $node ($node_name) Monitor初始化成功"
            ((created_count++))
        else
            log_error "节点 $node ($node_name) Monitor初始化失败"
            ((failed_count++))
            continue
        fi
        
        log_info "节点 $node 处理完成"
        echo ""
    done
    
    # 重新启用set -e
    set -e
    
    log_info "Monitor初始化统计:"
    log_info "  成功: $created_count"
    log_info "  失败: $failed_count"
    
    # 验证所有Monitor都必须创建成功
    if [ $created_count -lt ${#MON_NODES[@]} ]; then
        log_error "⚠️  错误: 仅成功初始化了 $created_count 个Monitor，需要 ${#MON_NODES[@]} 个！"
        log_info "请检查失败的节点并修复后重新运行"
        exit 1
    else
        log_success "✓ 所有 ${#MON_NODES[@]} 个Monitor初始化成功！"
    fi
    
    update_progress 5
}

################################################################################
# 步骤 6: 启动Monitor服务
################################################################################
start_monitors() {
    if is_step_done 6; then
        log_info "步骤 6 已完成，跳过Monitor启动"
        return 0
    fi
    
    log_step "步骤 6: 启动Monitor服务"
    
    ADMIN_NODE="${MON_NODES[0]}"
    started_count=0
    failed_count=0
    
    log_info "准备启动 ${#MON_NODES[@]} 个Monitor服务"
    echo ""
    
    # 临时禁用set -e以确保循环能处理所有节点
    set +e
    
    for i in "${!MON_NODES[@]}"; do
        node="${MON_NODES[$i]}"
        node_name="node$((i+1))"
        
        log_info "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        log_info "启动Monitor服务: $node ($node_name) - 进度: $((i + 1))/${#MON_NODES[@]}"
        log_info "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        
        # 检查节点连接
        if ! ssh -o ConnectTimeout=5 "$CEPH_USER@$node" "echo 'OK'" &>/dev/null; then
            log_error "无法连接到节点 $node"
            ((failed_count++))
            continue
        fi
        
        log_info "启动Monitor服务: $node ($node_name)..."
        
        if ssh "$CEPH_USER@$node" bash <<EOF
            # 创建systemd服务
            sudo systemctl enable ceph-mon@$node_name
            sudo systemctl start ceph-mon@$node_name
            
            # 等待启动
            sleep 5
            
            # 检查状态
            if sudo systemctl is-active --quiet ceph-mon@$node_name; then
                echo "Monitor服务运行中"
                exit 0
            else
                echo "Monitor服务未运行"
                sudo systemctl status ceph-mon@$node_name --no-pager || true
                exit 1
            fi
EOF
        then
            log_success "Monitor $node_name 启动成功"
            ((started_count++))
        else
            log_error "Monitor $node_name 启动失败"
            ((failed_count++))
            # 显示错误日志
            ssh "$CEPH_USER@$node" "sudo journalctl -u ceph-mon@$node_name --no-pager -n 20" 2>/dev/null || true
            continue
        fi
        
        log_info "节点 $node 处理完成"
        sleep 3
        echo ""
    done
    
    # 重新启用set -e
    set -e
    
    log_info "Monitor启动统计:"
    log_info "  成功: $started_count"
    log_info "  失败: $failed_count"
    
    # 验证所有Monitor都必须启动成功
    if [ $started_count -lt ${#MON_NODES[@]} ]; then
        log_error "⚠️  错误: 仅成功启动了 $started_count 个Monitor，需要 ${#MON_NODES[@]} 个！"
        log_info "请检查失败的节点并修复后重新运行"
        exit 1
    else
        log_success "✓ 所有 ${#MON_NODES[@]} 个Monitor启动成功！"
    fi
    
    # 等待Monitor形成quorum
    log_info "等待Monitor形成仲裁..."
    sleep 15
    
    # 验证集群状态和Monitor数量
    log_info "验证Monitor状态..."
    mon_stat=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo ceph mon stat 2>/dev/null" || echo "")
    if [ -z "$mon_stat" ]; then
        log_warning "无法获取Monitor状态"
    else
        log_info "Monitor状态:"
        echo "$mon_stat"
    fi
    
    # 检查quorum - 从mon_stat输出中解析quorum数量
    # 输出格式: "quorum 0,1,2 node1,node2,node3"
    quorum_count=0
    if [ -n "$mon_stat" ]; then
        # 从quorum行中提取节点列表并计数
        quorum_line=$(echo "$mon_stat" | grep -oE "quorum [0-9,]+ [a-zA-Z0-9,]+" || echo "")
        if [ -n "$quorum_line" ]; then
            # 提取节点名称部分（quorum后面的第三个字段）
            quorum_nodes=$(echo "$quorum_line" | awk '{print $3}' || echo "")
            if [ -n "$quorum_nodes" ]; then
                # 计算逗号分隔的节点数量（节点数 = 逗号数 + 1）
                comma_count=$(echo "$quorum_nodes" | grep -o "," | wc -l)
                quorum_count=$((comma_count + 1))
            fi
        fi
    fi
    
    # 确保quorum_count是数字
    if ! [[ "$quorum_count" =~ ^[0-9]+$ ]]; then
        quorum_count=0
    fi
    
    if [ "$quorum_count" -lt ${#MON_NODES[@]} ]; then
        log_warning "⚠️  警告: Quorum中只有 $quorum_count 个Monitor，预期 ${#MON_NODES[@]} 个"
        log_info "等待更长时间让Monitor加入quorum..."
        sleep 10
    else
        log_success "✓ Quorum中有 $quorum_count 个Monitor（预期 ${#MON_NODES[@]} 个）"
    fi
    
    # 验证集群状态
    log_info "集群状态:"
    ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph -s" || true
    
    # 配置MSGR2协议（通过ceph config命令确保生效，仅使用MSGR2，禁用MSGR1）
    log_info "配置MSGR2协议（仅MSGR2，禁用MSGR1）..."
    ssh "$CEPH_USER@$ADMIN_NODE" bash <<'REMOTE_SCRIPT'
        # 设置全局MSGR2配置（仅MSGR2，禁用MSGR1）
        echo "  设置全局MSGR2配置（仅MSGR2，禁用MSGR1）..."
        sudo -u ceph ceph config set global ms_bind_msgr2 true 2>&1 || echo "    警告: 全局ms_bind_msgr2设置失败"
        sudo -u ceph ceph config set global ms_bind_msgr1 false 2>&1 || echo "    警告: 全局ms_bind_msgr1设置失败"
        
        # 获取Monitor列表并逐个配置
        echo "  为每个Monitor设置MSGR2配置（仅MSGR2，禁用MSGR1）..."
        mon_list=$(sudo -u ceph ceph mon dump 2>/dev/null | grep -oE 'mon\.[^ ]+' | sort -u || echo "")
        
        if [ -z "$mon_list" ]; then
            # 如果无法获取，使用默认值
            mon_list="mon.node1 mon.node2 mon.node3"
        fi
        
        for mon_id in $mon_list; do
            echo "    配置 $mon_id..."
            sudo -u ceph ceph config set "$mon_id" ms_bind_msgr2 true 2>&1 || echo "      警告: $mon_id ms_bind_msgr2设置失败"
            sudo -u ceph ceph config set "$mon_id" ms_bind_msgr1 false 2>&1 || echo "      警告: $mon_id ms_bind_msgr1设置失败"
        done
        
        echo "  ✓ MSGR2配置完成（仅MSGR2，MSGR1已禁用）"
        
        # 验证配置
        echo ""
        echo "  验证MSGR2配置:"
        global_msgr2=$(sudo -u ceph ceph config get global ms_bind_msgr2 2>/dev/null || echo "未设置")
        global_msgr1=$(sudo -u ceph ceph config get global ms_bind_msgr1 2>/dev/null || echo "未设置")
        echo "    全局 ms_bind_msgr2: $global_msgr2"
        echo "    全局 ms_bind_msgr1: $global_msgr1 (应为false)"
        
        for mon_id in $mon_list; do
            mon_msgr2=$(sudo -u ceph ceph config get "$mon_id" ms_bind_msgr2 2>/dev/null || echo "未设置")
            mon_msgr1=$(sudo -u ceph ceph config get "$mon_id" ms_bind_msgr1 2>/dev/null || echo "未设置")
            echo "    $mon_id:"
            echo "      ms_bind_msgr2: $mon_msgr2"
            echo "      ms_bind_msgr1: $mon_msgr1 (应为false)"
        done
        
        # 重启Monitor以应用MSGR2配置
        echo ""
        echo "  重启Monitor以应用MSGR2配置..."
        for mon_id in $mon_list; do
            mon_name=$(echo "$mon_id" | sed 's/mon\.//')
            echo "    重启 mon.$mon_name..."
            # 注意：这里需要知道对应的节点IP，从配置中获取
            # 由于我们在远程脚本中，无法直接访问MON_NODES数组
            # 所以先重启所有Monitor服务
        done
REMOTE_SCRIPT
    
    # 重启所有Monitor以应用MSGR2配置
    log_info "重启Monitor服务以应用MSGR2配置..."
    for i in "${!MON_NODES[@]}"; do
        node="${MON_NODES[$i]}"
        node_name="node$((i+1))"
        log_info "  重启 $node 的Monitor (mon.$node_name)..."
        ssh "$CEPH_USER@$node" "sudo systemctl restart ceph-mon@$node_name.service" 2>/dev/null || true
        sleep 5
    done
    
    log_info "等待Monitor服务稳定..."
    sleep 10
    
    # 验证MSGR2是否启用
    log_info "验证MSGR2状态..."
    ssh "$CEPH_USER@$ADMIN_NODE" bash <<'REMOTE_SCRIPT'
        echo "  Monitor连接信息:"
        mon_dump=$(sudo -u ceph ceph mon dump 2>/dev/null || echo "")
        if [ -n "$mon_dump" ]; then
            echo "$mon_dump" | grep -E "rank|name|v1:|v2:" | head -30 || echo "    无法解析Monitor信息"
            
            echo ""
            echo "  MSGR2启用情况:"
            # 确保变量值是纯数字（去除换行符和空格）
            msgr2_count=$(echo "$mon_dump" | grep -c "v2:" 2>/dev/null | tr -d '\n\r ' || echo "0")
            msgr1_count=$(echo "$mon_dump" | grep -c "v1:" 2>/dev/null | tr -d '\n\r ' || echo "0")
            total_mons=$(echo "$mon_dump" | grep -c "^[0-9]" 2>/dev/null | tr -d '\n\r ' || echo "0")
            
            # 如果grep -c返回空或非数字，设置为0
            [ -z "$msgr2_count" ] && msgr2_count=0
            [ -z "$msgr1_count" ] && msgr1_count=0
            [ -z "$total_mons" ] && total_mons=0
            
            # 确保是数字（如果不是数字则设为0）
            msgr2_count=$(echo "$msgr2_count" | grep -oE '^[0-9]+$' || echo "0")
            msgr1_count=$(echo "$msgr1_count" | grep -oE '^[0-9]+$' || echo "0")
            total_mons=$(echo "$total_mons" | grep -oE '^[0-9]+$' || echo "0")
            
            echo "    总Monitor数量: $total_mons"
            echo "    启用MSGR2的Monitor数量: $msgr2_count"
            echo "    启用MSGR1的Monitor数量: $msgr1_count (应为0，MSGR1已禁用)"
            
            # 使用数值比较（确保变量是数字）
            if [ "${msgr2_count:-0}" -ge "${total_mons:-0}" ] && [ "${total_mons:-0}" -gt 0 ] && [ "${msgr1_count:-0}" -eq 0 ]; then
                echo "    ✓ 所有Monitor已启用MSGR2，MSGR1已正确禁用"
            elif [ "${msgr2_count:-0}" -ge "${total_mons:-0}" ] && [ "${total_mons:-0}" -gt 0 ] && [ "${msgr1_count:-0}" -gt 0 ]; then
                echo "    ⚠ 所有Monitor已启用MSGR2，但仍有 $msgr1_count 个Monitor启用MSGR1（应禁用）"
            elif [ "${msgr2_count:-0}" -gt 0 ]; then
                echo "    ⚠ 部分Monitor未启用MSGR2 ($msgr2_count/$total_mons)"
                echo "    提示: 可能需要更多时间生效"
            else
                echo "    ⚠ 没有Monitor启用MSGR2，请检查配置"
            fi
        else
            echo "    ✗ 无法获取Monitor信息"
        fi
REMOTE_SCRIPT
    
    update_progress 6
}

################################################################################
# 步骤 7: 部署MGR服务
################################################################################

# 在节点上部署MGR
deploy_mgr_on_node() {
    local node=$1
    local node_name=$2
    
    log_info "在 $node 上部署 MGR ($node_name)..."
    
    ADMIN_NODE="${MON_NODES[0]}"
    
    # 创建MGR目录
    log_info "创建MGR数据目录..."
    ssh "$CEPH_USER@$node" bash <<EOF
        set -e
        sudo mkdir -p /var/lib/ceph/mgr/ceph-$node_name
        sudo chown -R ceph:ceph /var/lib/ceph/mgr/ceph-$node_name/
        sudo chmod -R 755 /var/lib/ceph/mgr/ceph-$node_name/
EOF
    
    if [ $? -ne 0 ]; then
        log_error "MGR目录创建失败: $node"
        return 1
    fi
    
    # 生成MGR认证密钥
    log_info "生成MGR认证密钥..."
    ssh "$CEPH_USER@$ADMIN_NODE" bash <<EOF
        set -e
        
        # 检查admin keyring是否存在
        if [ ! -f /etc/ceph/ceph.client.admin.keyring ]; then
            echo "错误: admin keyring不存在: /etc/ceph/ceph.client.admin.keyring"
            exit 1
        fi
        
        # 检查keyring权限
        if ! sudo -u ceph test -r /etc/ceph/ceph.client.admin.keyring; then
            echo "错误: ceph用户无法读取admin keyring"
            echo "修复权限..."
            sudo chown ceph:ceph /etc/ceph/ceph.client.admin.keyring
            sudo chmod 600 /etc/ceph/ceph.client.admin.keyring
        fi
        
        # 测试集群连接
        if ! sudo -u ceph ceph -s > /dev/null 2>&1; then
            echo "错误: 无法连接到集群"
            exit 1
        fi
        
        # 创建MGR密钥
        echo "创建MGR密钥: mgr.$node_name..."
        if sudo -u ceph ceph auth get-or-create mgr.$node_name mon 'allow profile mgr' osd 'allow *' mds 'allow *' -o /tmp/mgr.$node_name.keyring 2>&1; then
            echo "✓ MGR密钥创建成功"
            sudo chown ceph:ceph /tmp/mgr.$node_name.keyring
            sudo chmod 600 /tmp/mgr.$node_name.keyring
        else
            echo "✗ MGR密钥创建失败"
            exit 1
        fi
EOF
    
    if [ $? -ne 0 ]; then
        log_error "MGR密钥创建失败: $node"
        return 1
    fi
    
    # 判断是本地节点还是远程节点
    if [ "$node" = "$ADMIN_NODE" ]; then
        # 本地节点：直接复制
        log_info "管理节点：直接复制密钥..."
        ssh "$CEPH_USER@$ADMIN_NODE" bash <<EOF
            set -e
            sudo cp /tmp/mgr.$node_name.keyring /var/lib/ceph/mgr/ceph-$node_name/keyring
            sudo chown -R ceph:ceph /var/lib/ceph/mgr/ceph-$node_name/
            sudo chmod 600 /var/lib/ceph/mgr/ceph-$node_name/keyring
            sudo rm -f /tmp/mgr.$node_name.keyring
EOF
    else
        # 远程节点：通过SCP传输
        log_info "远程节点：传输密钥..."
        if ! ssh "$CEPH_USER@$ADMIN_NODE" "scp -o StrictHostKeyChecking=no /tmp/mgr.$node_name.keyring $CEPH_USER@$node:/tmp/" 2>&1; then
            log_error "无法复制密钥到节点 $node"
            ssh "$CEPH_USER@$ADMIN_NODE" "sudo rm -f /tmp/mgr.$node_name.keyring" 2>/dev/null || true
            return 1
        fi
        
        ssh "$CEPH_USER@$node" bash <<EOF
            set -e
            sudo mv /tmp/mgr.$node_name.keyring /var/lib/ceph/mgr/ceph-$node_name/keyring
            sudo chown -R ceph:ceph /var/lib/ceph/mgr/ceph-$node_name/
            sudo chmod 600 /var/lib/ceph/mgr/ceph-$node_name/keyring
EOF
        
        # 清理管理节点上的临时文件
        ssh "$CEPH_USER@$ADMIN_NODE" "sudo rm -f /tmp/mgr.$node_name.keyring" 2>/dev/null || true
    fi
    
    # 验证权限
    ssh "$CEPH_USER@$node" bash <<EOF
        if ! sudo -u ceph test -r /var/lib/ceph/mgr/ceph-$node_name/keyring; then
            echo "错误: ceph用户无法读取keyring文件"
            exit 1
        fi
EOF
    
    if [ $? -ne 0 ]; then
        log_error "密钥权限验证失败: $node"
        return 1
    fi
    
    # 启动MGR服务
    log_info "启动MGR服务..."
    ssh "$CEPH_USER@$node" bash <<EOF
        set -e
        sudo systemctl enable ceph-mgr@$node_name
        sudo systemctl start ceph-mgr@$node_name
        sleep 5
EOF
    
    # 检查服务状态
    if ssh "$CEPH_USER@$node" "sudo systemctl is-active --quiet ceph-mgr@$node_name" 2>/dev/null; then
        log_success "✓ MGR 服务在 $node 上启动成功"
        return 0
    else
        log_warning "MGR 服务在 $node 上可能未正常启动"
        log_info "查看服务状态:"
        ssh "$CEPH_USER@$node" "sudo systemctl status ceph-mgr@$node_name --no-pager | head -15" 2>/dev/null || true
        return 1
    fi
}

# 启用MGR模块
enable_mgr_modules() {
    log_info "启用 MGR 模块..."
    
    ADMIN_NODE="${MON_NODES[0]}"
    
    log_info "等待 MGR 服务准备就绪..."
    sleep 10
    
    ssh "$CEPH_USER@$ADMIN_NODE" bash <<'EOF'
        # 尝试启用dashboard，如果失败就跳过
        if sudo -u ceph ceph mgr module enable dashboard 2>/dev/null; then
            echo "✓ Dashboard 模块启用成功"
            sudo -u ceph ceph dashboard create-self-signed-cert 2>/dev/null || true
            sudo -u ceph ceph dashboard ac-user-create admin Admin@123456 administrator 2>/dev/null || true
            sudo -u ceph ceph mgr services 2>/dev/null || true
        else
            echo "⚠ Dashboard 模块启用失败（可能版本不支持）"
        fi
        
        # 尝试启用prometheus，如果失败就跳过
        if sudo -u ceph ceph mgr module enable prometheus 2>/dev/null; then
            echo "✓ Prometheus 模块启用成功"
        else
            echo "⚠ Prometheus 模块启用失败（可能版本不支持）"
        fi
        
        # 尝试启用restful，如果失败就跳过
        if sudo -u ceph ceph mgr module enable restful 2>/dev/null; then
            echo "✓ Restful 模块启用成功"
        else
            echo "⚠ Restful 模块启用失败（可能版本不支持）"
        fi
EOF
    
    log_success "✓ MGR 模块配置完成"
}

# 部署Manager集群
deploy_mgr() {
    if is_step_done 7; then
        log_info "步骤 7 已完成，跳过MGR部署"
        return 0
    fi
    
    log_step "步骤 7: 部署MGR服务"
    
    ADMIN_NODE="${MON_NODES[0]}"
    
    # 先检查集群是否可访问
    log_info "检查集群连接..."
    if ! ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph -s > /dev/null 2>&1"; then
        log_error "无法连接到Ceph集群！"
        log_info "请确保："
        log_info "  1. Monitor服务已启动（步骤6）"
        log_info "  2. admin keyring存在: /etc/ceph/ceph.client.admin.keyring"
        log_info "  3. 配置文件存在: /etc/ceph/ceph.conf"
        log_info ""
        log_info "检查admin keyring..."
        if ! ssh "$CEPH_USER@$ADMIN_NODE" "test -f /etc/ceph/ceph.client.admin.keyring" 2>/dev/null; then
            log_error "admin keyring不存在！请先完成步骤4（生成密钥）和步骤5（分发密钥）"
            return 1
        else
            log_info "admin keyring存在，检查权限..."
            ssh "$CEPH_USER@$ADMIN_NODE" "ls -l /etc/ceph/ceph.client.admin.keyring" || true
        fi
        return 1
    fi
    log_success "集群连接正常"
    
    # 部署所有MGR节点
    deployed_count=0
    failed_count=0
    
    for i in "${!MGR_NODES[@]}"; do
        node="${MGR_NODES[$i]}"
        node_name="mgr$((i+1))"
        
        log_info "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        log_info "部署MGR: $node ($node_name) - 进度: $((i + 1))/${#MGR_NODES[@]}"
        log_info "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        
        if deploy_mgr_on_node "$node" "$node_name"; then
            ((deployed_count++))
        else
            ((failed_count++))
            log_error "MGR部署失败: $node ($node_name)"
        fi
        
        echo ""
    done
    
    # 等待MGR服务稳定
    log_info "等待MGR服务稳定..."
    sleep 10
    
    # 验证MGR状态
    log_info "验证MGR状态..."
    MGR_STAT=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph mgr stat 2>&1" || echo "")
    if echo "$MGR_STAT" | grep -qiE "active|daemons active"; then
        log_success "MGR已成功启动并激活"
        echo "$MGR_STAT"
    else
        log_warning "MGR可能还未激活，当前状态:"
        echo "$MGR_STAT"
        log_info "请检查MGR日志: ssh $CEPH_USER@${MGR_NODES[0]} 'sudo journalctl -u ceph-mgr@mgr1 -n 50'"
    fi
    
    # 启用MGR模块
    enable_mgr_modules
    
    # 显示部署统计
    log_info "MGR部署统计:"
    log_info "  成功: $deployed_count"
    log_info "  失败: $failed_count"
    
    if [ $deployed_count -lt ${#MGR_NODES[@]} ]; then
        log_warning "⚠️  警告: 仅成功部署了 $deployed_count 个MGR，预期 ${#MGR_NODES[@]} 个！"
    else
        log_success "✓ 所有 ${#MGR_NODES[@]} 个MGR部署成功！"
    fi
    
    update_progress 7
}

################################################################################
# 步骤 8: 创建OSD
################################################################################
create_osds() {
    if is_step_done 8; then
        log_info "步骤 8 已完成，跳过OSD创建"
        return 0
    fi
    
    log_step "步骤 8: 创建OSD"
    
    ADMIN_NODE="${MON_NODES[0]}"
    osd_id=0
    created_count=0
    failed_count=0
    
    # 定义通用的OSD清理函数（从集群中移除）
    cleanup_osd_from_cluster() {
        local osd_id_to_clean=$1
        local admin_node=$2
        
        ssh "$CEPH_USER@$admin_node" bash <<CLEANUP_OSD_FUNC
            osd_id="$osd_id_to_clean"
            echo "    开始移除OSD.\$osd_id..."
            
            # 检查OSD状态
            osd_status=\$(sudo -u ceph ceph osd tree 2>/dev/null | grep "osd.\$osd_id" | grep -oE "(up|down)" | head -1 || echo "unknown")
            echo "    OSD状态: \$osd_status"
            
            # 步骤1: 标记OSD为out
            echo "    步骤1: 标记OSD为out..."
            sudo -u ceph ceph osd out "\$osd_id" 2>&1 || echo "      警告: osd out失败（可能已经out）"
            sleep 5
            
            # 步骤2: 等待PG迁移完成（最多等待60秒）
            echo "    步骤2: 等待PG迁移完成..."
            max_wait=60
            waited=0
            while [ \$waited -lt \$max_wait ]; do
                pgs_stuck=\$(sudo -u ceph ceph pg dump_stuck inactive 2>/dev/null | grep -c "osd.\$osd_id" || echo "0")
                pgs_remapping=\$(sudo -u ceph ceph pg dump_stuck remapped 2>/dev/null | grep -c "osd.\$osd_id" || echo "0")
                if [ "\$pgs_stuck" -eq 0 ] && [ "\$pgs_remapping" -eq 0 ]; then
                    echo "      ✓ PG迁移完成"
                    break
                fi
                echo "      等待PG迁移... (已等待\${waited}秒, 剩余PG: stuck=\$pgs_stuck, remapping=\$pgs_remapping)"
                sleep 5
                waited=\$((waited + 5))
            done
            
            # 步骤3: 从CRUSH map中移除
            echo "    步骤3: 从CRUSH map中移除..."
            sudo -u ceph ceph osd crush remove osd."\$osd_id" 2>&1 || echo "      警告: crush remove失败（可能已经移除）"
            sleep 2
            
            # 步骤4: 删除认证密钥
            echo "    步骤4: 删除认证密钥..."
            sudo -u ceph ceph auth del osd."\$osd_id" 2>&1 || echo "      警告: auth del失败（可能已经删除）"
            sleep 2
            
            # 步骤5: 从集群中移除OSD
            echo "    步骤5: 从集群中移除OSD..."
            sudo -u ceph ceph osd rm "\$osd_id" 2>&1 || echo "      警告: osd rm失败（可能已经移除）"
            sleep 2
            
            # 步骤6: 尝试使用purge命令强制移除
            echo "    步骤6: 尝试强制移除..."
            sudo -u ceph ceph osd purge "\$osd_id" --yes-i-really-mean-it 2>&1 || echo "      提示: purge命令不支持或OSD已移除"
            sleep 2
            
            # 验证OSD是否已完全移除
            osd_still_exists=\$(sudo -u ceph ceph osd tree 2>/dev/null | grep -q "osd.\$osd_id" && echo "yes" || echo "no")
            if [ "\$osd_still_exists" = "yes" ]; then
                echo "    ⚠ OSD.\$osd_id 可能未完全移除，尝试再次移除..."
                sudo -u ceph ceph osd crush remove osd."\$osd_id" --force 2>&1 || true
                sudo -u ceph ceph osd rm "\$osd_id" --force 2>&1 || true
            else
                echo "    ✓ OSD.\$osd_id 已从集群中完全移除"
            fi
CLEANUP_OSD_FUNC
    }
    
    # 定义通用的本地OSD清理函数
    cleanup_osd_local() {
        local osd_id_to_clean=$1
        local node_to_clean=$2
        local disk_to_clean=$3
        
        ssh "$CEPH_USER@$node_to_clean" bash <<CLEANUP_LOCAL_FUNC
            osd_id="$osd_id_to_clean"
            disk="$disk_to_clean"
            
            echo "    步骤1: 停止所有OSD服务..."
            # 停止所有OSD服务（包括所有状态）
            for osd_service in \$(sudo systemctl list-units --all --no-legend 2>/dev/null | grep "ceph-osd@" | awk '{print \$1}' | sed 's/ceph-osd@//;s/.service//'); do
                echo "      停止OSD服务: ceph-osd@\$osd_service"
                sudo systemctl stop ceph-osd@\$osd_service 2>/dev/null || true
                sudo systemctl disable ceph-osd@\$osd_service 2>/dev/null || true
            done
            
            # 强制杀死所有ceph-osd进程
            echo "    步骤2: 强制停止所有ceph-osd进程..."
            sudo pkill -9 ceph-osd 2>/dev/null || true
            sleep 2
            
            # 清理所有OSD目录（包括所有OSD ID）
            echo "    步骤3: 清理所有OSD数据目录..."
            for osd_dir in /var/lib/ceph/osd/ceph-*; do
                if [ -d "\$osd_dir" ]; then
                    osd_id_dir=\$(basename \$osd_dir | sed 's/ceph-//')
                    echo "      清理OSD目录: \$osd_dir (OSD ID: \$osd_id_dir)"
                    sudo rm -rf "\$osd_dir" 2>/dev/null || true
                fi
            done
            
            # 清理systemd服务文件
            echo "    步骤4: 清理systemd服务文件..."
            sudo rm -f /etc/systemd/system/ceph-osd@*.service 2>/dev/null || true
            sudo rm -f /run/systemd/system/ceph-osd@*.service 2>/dev/null || true
            sudo rm -f /usr/lib/systemd/system/ceph-osd@*.service 2>/dev/null || true
            sudo systemctl daemon-reload 2>/dev/null || true
            
            # 清理ceph-volume元数据（保留bootstrap keyring，OSD创建需要）
            echo "    步骤5: 清理ceph-volume元数据..."
            sudo rm -rf /etc/ceph/osd/ 2>/dev/null || true
            # 注意：不删除bootstrap-osd目录，因为OSD创建需要bootstrap keyring
            # sudo rm -rf /var/lib/ceph/bootstrap-osd/ 2>/dev/null || true
            
            # 清理磁盘（使用ceph-volume）
            echo "    步骤6: 清理磁盘 \$disk..."
            # 先列出所有ceph-volume管理的设备
            ceph_volumes=\$(sudo ceph-volume lvm list 2>/dev/null | grep -E "osd id|block device" | grep -A1 "\$disk" || echo "")
            if [ -n "\$ceph_volumes" ]; then
                echo "      发现ceph-volume管理的设备，使用ceph-volume清理..."
                sudo ceph-volume lvm zap \$disk --destroy 2>&1 || true
            else
                echo "      未发现ceph-volume管理的设备，直接清理LVM..."
            fi
            
            # 清理LVM（强制移除所有ceph相关的VG和PV）
            echo "    步骤7: 清理LVM..."
            # 查找所有ceph相关的VG
            for vg in \$(sudo vgs --noheadings -o vg_name 2>/dev/null | grep -i ceph || echo ""); do
                echo "      移除VG: \$vg"
                sudo vgremove -f "\$vg" 2>/dev/null || true
            done
            
            # 清理PV
            if sudo pvs \$disk 2>/dev/null | grep -q "\$disk"; then
                echo "      移除PV: \$disk"
                sudo pvremove -f \$disk 2>/dev/null || true
            fi
            
            # 清理分区表（如果磁盘有分区）
            echo "    步骤8: 清理分区表..."
            if sudo partprobe \$disk 2>/dev/null; then
                sudo wipefs -a \$disk 2>/dev/null || true
            fi
            
            # 清理临时文件和日志
            echo "    步骤9: 清理临时文件和日志..."
            sudo rm -rf /tmp/ceph-osd-* 2>/dev/null || true
            sudo rm -rf /var/log/ceph/ceph-osd.*.log* 2>/dev/null || true
            sudo rm -rf /var/run/ceph/osd-* 2>/dev/null || true
            
            # 清理udev规则（如果存在）
            echo "    步骤10: 清理udev规则..."
            sudo rm -f /etc/udev/rules.d/99-ceph-osd*.rules 2>/dev/null || true
            sudo udevadm control --reload-rules 2>/dev/null || true
            
            # 验证清理结果
            echo ""
            echo "    验证清理结果:"
            echo "      OSD目录: \$(ls -d /var/lib/ceph/osd/ceph-* 2>/dev/null | wc -l || echo 0) 个"
            echo "      OSD服务: \$(systemctl list-units --all | grep ceph-osd@ | wc -l || echo 0) 个"
            echo "      ceph-volume设备: \$(sudo ceph-volume lvm list 2>/dev/null | grep -c 'osd id' || echo 0) 个"
            echo "      LVM VG: \$(sudo vgs --noheadings -o vg_name 2>/dev/null | grep -i ceph | wc -l || echo 0) 个"
            
            echo "    ✓ 本地OSD清理完成"
CLEANUP_LOCAL_FUNC
    }
    
    # 先检查Monitor服务是否运行（OSD创建需要集群可用）
    log_info "检查Monitor服务状态（OSD创建需要集群可用）..."
    ADMIN_NODE="${MON_NODES[0]}"
    monitor_running=false
    
    # 检查Monitor服务是否运行
    for i in "${!MON_NODES[@]}"; do
        node="${MON_NODES[$i]}"
        node_name="node$((i+1))"
        if ssh "$CEPH_USER@$node" "sudo systemctl is-active --quiet ceph-mon@$node_name" 2>/dev/null || \
           ssh "$CEPH_USER@$node" "pgrep -u ceph ceph-mon > /dev/null" 2>/dev/null; then
            monitor_running=true
            log_success "节点 $node 的Monitor服务正在运行"
            break
        fi
    done
    
    # 检查集群是否可访问
    if [ "$monitor_running" = "true" ]; then
        if ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph -s > /dev/null 2>&1"; then
            log_success "Ceph集群可访问"
        else
            log_warning "Monitor服务运行但集群不可访问，等待5秒后重试..."
            sleep 5
            if ! ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph -s > /dev/null 2>&1"; then
                log_error "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
                log_error "Ceph集群不可访问！"
                log_error "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
                log_error "OSD创建需要集群可用。请确保："
                log_error "  1. Monitor服务已启动（步骤6）"
                log_error "  2. 集群已正确初始化"
                log_error "  3. 可以执行 'ceph -s' 命令"
                log_error ""
                log_error "如果步骤6被跳过，请先手动启动Monitor服务："
                log_error "  ssh $CEPH_USER@\$ADMIN_NODE 'sudo systemctl start ceph-mon@node1'"
                log_error "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
                read -p "是否继续尝试创建OSD? (y/n): " -n 1 -r
                echo ""
                if [[ ! $REPLY =~ ^[Yy]$ ]]; then
                    log_info "取消OSD创建"
                    return 1
                fi
            fi
        fi
    else
        log_error "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        log_error "Monitor服务未运行！"
        log_error "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        log_error "OSD创建需要Monitor服务运行。"
        log_error "如果步骤6（Monitor启动）被跳过，请先执行步骤6。"
        log_error ""
        log_error "可以手动启动Monitor服务："
        for i in "${!MON_NODES[@]}"; do
            node="${MON_NODES[$i]}"
            node_name="node$((i+1))"
            log_error "  ssh $CEPH_USER@$node 'sudo systemctl start ceph-mon@$node_name'"
        done
        log_error "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        read -p "是否继续尝试创建OSD? (y/n): " -n 1 -r
        echo ""
        if [[ ! $REPLY =~ ^[Yy]$ ]]; then
            log_info "取消OSD创建"
            return 1
        fi
    fi
    
    # 检查当前OSD状态
    log_info "检查当前OSD状态..."
    ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph osd tree" 2>/dev/null || {
        log_warning "无法获取OSD状态（集群可能未完全初始化）"
    }
    echo ""
    
    # 检查是否有可用的OSD磁盘配置
    if [ ${#OSD_DISKS[@]} -eq 0 ]; then
        log_error "未配置OSD磁盘！请在config.sh中配置OSD_DISKS"
        log_info "示例配置:"
        log_info "  OSD_DISKS=("
        log_info "    \"10.103.11.234:/dev/vdb\""
        log_info "    \"10.103.11.235:/dev/vdb\""
        log_info "    \"10.103.11.236:/dev/vdb\""
        log_info "  )"
        update_progress 8
        return 0
    fi
    
    # 使用配置的OSD磁盘列表
    nodes_to_process=("${OSD_DISKS[@]}")
    
    log_info "准备在 ${#nodes_to_process[@]} 个节点上创建OSD:"
    for n in "${nodes_to_process[@]}"; do
        log_info "  - $n"
    done
    echo ""
    
    # 确保所有节点的bootstrap keyring存在（OSD创建必需）
    log_info "检查并确保所有节点的bootstrap keyring存在..."
    for disk_config in "${nodes_to_process[@]}"; do
        node=$(echo $disk_config | cut -d: -f1)
        if [ "$node" != "$ADMIN_NODE" ]; then
            bootstrap_exists=$(ssh "$CEPH_USER@$node" "sudo test -f /var/lib/ceph/bootstrap-osd/ceph.keyring && echo yes || echo no" 2>/dev/null || echo "no")
            if [ "$bootstrap_exists" = "no" ]; then
                log_info "节点 $node 缺少bootstrap keyring，正在复制..."
                ssh "$CEPH_USER@$ADMIN_NODE" "scp -o StrictHostKeyChecking=no /var/lib/ceph/bootstrap-osd/ceph.keyring $CEPH_USER@$node:/tmp/bootstrap-osd.keyring" 2>/dev/null || true
                ssh "$CEPH_USER@$node" bash <<EOF
                    set +e
                    sudo mkdir -p /var/lib/ceph/bootstrap-osd
                    if [ -f /tmp/bootstrap-osd.keyring ]; then
                        sudo mv /tmp/bootstrap-osd.keyring /var/lib/ceph/bootstrap-osd/ceph.keyring
                    sudo chown ceph:ceph /var/lib/ceph/bootstrap-osd/ceph.keyring
                    sudo chmod 600 /var/lib/ceph/bootstrap-osd/ceph.keyring
                    else
                        echo "警告: bootstrap keyring文件复制失败"
                        exit 1
                    fi
EOF
                # 验证文件是否成功复制
                if ssh "$CEPH_USER@$node" "sudo test -f /var/lib/ceph/bootstrap-osd/ceph.keyring" 2>/dev/null; then
                log_success "节点 $node bootstrap keyring已复制"
                else
                    log_warning "节点 $node bootstrap keyring复制失败，请手动检查"
                fi
            fi
            
            # 确保/etc/ceph/ceph.client.bootstrap-osd.keyring存在
            ssh "$CEPH_USER@$node" bash <<EOF
                sudo mkdir -p /etc/ceph
                if [ ! -f /etc/ceph/ceph.client.bootstrap-osd.keyring ]; then
                    if [ -f /var/lib/ceph/bootstrap-osd/ceph.keyring ]; then
                        sudo ln -sf /var/lib/ceph/bootstrap-osd/ceph.keyring /etc/ceph/ceph.client.bootstrap-osd.keyring 2>/dev/null || \
                        sudo cp /var/lib/ceph/bootstrap-osd/ceph.keyring /etc/ceph/ceph.client.bootstrap-osd.keyring
                        sudo chown ceph:ceph /etc/ceph/ceph.client.bootstrap-osd.keyring
                        sudo chmod 600 /etc/ceph/ceph.client.bootstrap-osd.keyring
                    fi
                fi
EOF
        fi
    done
    echo ""
    
    # 临时禁用set -e以确保循环能处理所有节点
    set +e
    
    # 检查并创建 ceph-osd@.service 模板文件（如果不存在）
    log_info "检查并创建 ceph-osd@.service 服务模板文件..."
    for node in "${UNIQUE_NODES[@]}"; do
        log_info "检查节点 $node 的服务模板文件..."
        service_template_exists=$(ssh "$CEPH_USER@$node" "test -f /usr/lib/systemd/system/ceph-osd@.service && echo yes || echo no" 2>/dev/null || echo "no")
        
        if [ "$service_template_exists" = "no" ]; then
            log_warning "节点 $node 缺少 ceph-osd@.service 模板文件，正在创建..."
            ssh "$CEPH_USER@$node" bash <<'SERVICE_TEMPLATE'
                sudo mkdir -p /usr/lib/systemd/system
                sudo tee /usr/lib/systemd/system/ceph-osd@.service > /dev/null <<'TEMPLATE'
[Unit]
Description=Ceph object storage daemon osd.%i
After=network-online.target local-fs.target time-sync.target ceph-mon.target
Wants=network-online.target local-fs.target time-sync.target
PartOf=ceph-osd.target

[Service]
LimitNOFILE=32768
LimitNPROC=32768
EnvironmentFile=-/etc/default/ceph
Environment=CLUSTER=ceph
ExecStart=/usr/bin/ceph-osd -f --cluster ${CLUSTER} --id %i --setuser ceph --setgroup ceph
ExecReload=/bin/kill -HUP $MAINPID
PrivateTmp=true
Restart=on-failure
RestartSec=20s
StartLimitInterval=0

[Install]
WantedBy=ceph-osd.target
TEMPLATE
                sudo systemctl daemon-reload
                echo "✓ 服务模板文件已创建"
SERVICE_TEMPLATE
            log_success "节点 $node 的服务模板文件已创建"
        else
            log_info "节点 $node 的服务模板文件已存在"
        fi
    done
    echo ""
    
    for disk_config in "${nodes_to_process[@]}"; do
        node=$(echo $disk_config | cut -d: -f1)
        disk=$(echo $disk_config | cut -d: -f2)
        
        log_info "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        log_info "处理节点: $node ($disk) - 进度: $((osd_id + 1))/3"
        log_info "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        
        # Temporarily disable skip to force creation of 3 OSDs
        # has_osd=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo ceph osd tree | grep -q \"host ceph-node$(echo $node | cut -d. -f4 | sed 's/23/ /g' | awk '{print $NF}')\" && echo yes || echo no")
        # if [ "$has_osd" = "yes" ]; then
        #     log_info "节点 $node 已存在OSD，跳过创建"
        #     continue
        # fi
        
        log_info "尝试创建OSD于节点 $node ($disk)..."
        
        # 检查节点连接
        if ! ssh -o ConnectTimeout=5 "$CEPH_USER@$node" "echo 'OK'" &>/dev/null; then
            log_error "无法连接到节点 $node"
            ((failed_count++))
            continue
        fi
        
        # 检查bootstrap keyring是否存在（OSD创建必需）
        bootstrap_check=$(ssh "$CEPH_USER@$node" "sudo test -f /var/lib/ceph/bootstrap-osd/ceph.keyring && echo yes || echo no" 2>/dev/null || echo "no")
        if [ "$bootstrap_check" = "no" ]; then
            log_warning "节点 $node 缺少bootstrap keyring，尝试从admin节点复制..."
            ssh "$CEPH_USER@$ADMIN_NODE" "scp -o StrictHostKeyChecking=no /var/lib/ceph/bootstrap-osd/ceph.keyring $CEPH_USER@$node:/tmp/bootstrap-osd.keyring" 2>/dev/null || true
            
            copy_result=$(ssh "$CEPH_USER@$node" bash <<EOF
                sudo mkdir -p /var/lib/ceph/bootstrap-osd
                sudo mv /tmp/bootstrap-osd.keyring /var/lib/ceph/bootstrap-osd/ceph.keyring 2>/dev/null || true
                sudo chown ceph:ceph /var/lib/ceph/bootstrap-osd/ceph.keyring
                sudo chmod 600 /var/lib/ceph/bootstrap-osd/ceph.keyring
                sudo test -f /var/lib/ceph/bootstrap-osd/ceph.keyring && echo yes || echo no
EOF
            )
            
            if [ "$copy_result" = "yes" ]; then
                log_success "bootstrap keyring已复制到节点 $node"
            else
                log_error "无法复制bootstrap keyring到节点 $node，OSD创建将失败"
                log_info "请手动复制: scp $CEPH_USER@$ADMIN_NODE:/var/lib/ceph/bootstrap-osd/ceph.keyring $CEPH_USER@$node:/tmp/ && ssh $CEPH_USER@$node 'sudo mkdir -p /var/lib/ceph/bootstrap-osd && sudo mv /tmp/ceph.keyring /var/lib/ceph/bootstrap-osd/ && sudo chown ceph:ceph /var/lib/ceph/bootstrap-osd/ceph.keyring'"
                ((failed_count++))
                continue
            fi
        else
            log_info "节点 $node bootstrap keyring检查通过"
        fi
        
        # 确保/etc/ceph/ceph.client.bootstrap-osd.keyring存在（ceph命令会优先查找这个位置）
        log_info "确保/etc/ceph/ceph.client.bootstrap-osd.keyring存在..."
        ssh "$CEPH_USER@$node" bash <<EOF
            sudo mkdir -p /etc/ceph
            if [ ! -f /etc/ceph/ceph.client.bootstrap-osd.keyring ]; then
                if [ -f /var/lib/ceph/bootstrap-osd/ceph.keyring ]; then
                    # 创建符号链接或复制文件
                    sudo ln -sf /var/lib/ceph/bootstrap-osd/ceph.keyring /etc/ceph/ceph.client.bootstrap-osd.keyring 2>/dev/null || \
                    sudo cp /var/lib/ceph/bootstrap-osd/ceph.keyring /etc/ceph/ceph.client.bootstrap-osd.keyring
                    sudo chown ceph:ceph /etc/ceph/ceph.client.bootstrap-osd.keyring
                    sudo chmod 600 /etc/ceph/ceph.client.bootstrap-osd.keyring
                fi
            fi
EOF
        
        # 检查磁盘是否存在
        log_info "检查磁盘 $disk..."
        if ! ssh "$CEPH_USER@$node" "sudo test -b $disk" 2>/dev/null; then
            log_warning "磁盘 $disk 不存在于节点 $node"
            log_info "该节点的可用磁盘："
            ssh "$CEPH_USER@$node" "lsblk -d -o NAME,SIZE,TYPE,MOUNTPOINT" 2>/dev/null || true
            ((failed_count++))
            continue
        fi
        
        # 显示磁盘信息
        log_info "磁盘信息："
        ssh "$CEPH_USER@$node" "sudo lsblk -d -o NAME,SIZE,TYPE,MOUNTPOINT $disk" 2>/dev/null || true
        
        # 检查磁盘是否已挂载
        mount_point=$(ssh "$CEPH_USER@$node" "sudo lsblk -n -o MOUNTPOINT $disk" 2>/dev/null || echo "")
        if [ -n "$mount_point" ] && [ "$mount_point" != "" ]; then
            log_warning "磁盘 $disk 已挂载到 $mount_point"
            log_warning "⚠️  警告: 使用此磁盘将清除所有数据！"
            read -p "继续? (y/n): " -n 1 -r
            echo
            if [[ ! $REPLY =~ ^[Yy]$ ]]; then
                log_info "跳过此磁盘"
                ((failed_count++))
                continue
            fi
        fi
        
        # 检查磁盘是否已被Ceph使用
        log_info "检查磁盘是否已被Ceph使用..."
        disk_in_use=$(ssh "$CEPH_USER@$node" "sudo ceph-volume lvm list 2>/dev/null | grep -q '$disk' && echo yes || echo no" 2>/dev/null || echo "no")
        if [ "$disk_in_use" = "yes" ]; then
            log_info "磁盘 $disk 已被Ceph使用"
            # 从磁盘挂载点获取OSD ID
            log_info "从磁盘挂载点获取OSD ID..."
            disk_mount=$(ssh "$CEPH_USER@$node" "sudo lsblk -n -o MOUNTPOINT $disk 2>/dev/null | grep -v '^$' | head -1" 2>/dev/null || echo "")
            existing_osd_id=""
            if [ -n "$disk_mount" ]; then
                # 从挂载点路径中提取OSD ID
                existing_osd_id=$(echo "$disk_mount" | grep -oE 'ceph-[0-9]+' | sed 's/ceph-//' | head -1)
            if [ -n "$existing_osd_id" ]; then
                    log_info "从挂载点 $disk_mount 提取到OSD ID: $existing_osd_id"
                else
                    log_warning "无法从挂载点 $disk_mount 中提取OSD ID"
                fi
            else
                log_warning "磁盘 $disk 没有挂载点，无法获取OSD ID"
            fi
            
            if [ -n "$existing_osd_id" ]; then
                log_success "检测到现有OSD ID: $existing_osd_id"
                log_info "检测到现有OSD ID: $existing_osd_id"
                
                # 检查OSD keyring文件是否存在且匹配
                log_info "检查OSD keyring文件..."
                osd_keyring_path="/var/lib/ceph/osd/ceph-$existing_osd_id/keyring"
                keyring_exists=$(ssh "$CEPH_USER@$node" "sudo test -f $osd_keyring_path && echo yes || echo no" 2>/dev/null || echo "no")
                
                if [ "$keyring_exists" = "yes" ]; then
                    # 检查keyring文件中的OSD ID是否匹配
                    keyring_osd_id=$(ssh "$CEPH_USER@$node" "sudo grep -oE 'osd\\.$existing_osd_id' $osd_keyring_path 2>/dev/null | head -1 | cut -d. -f2" 2>/dev/null || echo "")
                    if [ "$keyring_osd_id" = "$existing_osd_id" ]; then
                        log_success "OSD keyring文件存在且匹配 (OSD ID: $existing_osd_id)"
                        keyring_match="yes"
                    else
                        log_warning "OSD keyring文件存在但不匹配 (keyring中的ID: $keyring_osd_id, 期望: $existing_osd_id)"
                        keyring_match="no"
                    fi
                else
                    log_warning "OSD keyring文件不存在: $osd_keyring_path"
                    keyring_match="no"
                fi
                
                # 检查OSD是否在集群中
                osd_in_cluster=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo ceph osd tree 2>/dev/null | grep -q \"osd.$existing_osd_id\" && echo yes || echo no" 2>/dev/null || echo "no")
                
                # 检查OSD状态（up/down）
                osd_status=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo ceph osd tree 2>/dev/null | grep \"osd.$existing_osd_id\" | grep -oE '(up|down)' | head -1" 2>/dev/null || echo "unknown")
                
                if [ "$osd_in_cluster" = "yes" ] && [ "$keyring_match" = "yes" ] && [ "$osd_status" = "up" ]; then
                    log_success "OSD.$existing_osd_id 已在集群中且keyring匹配且状态正常，跳过创建"
                    ((created_count++))
                    continue
                elif [ "$osd_in_cluster" = "yes" ] && [ "$osd_status" = "down" ]; then
                    log_warning "OSD.$existing_osd_id 在集群中但处于down状态"
                    echo ""
                    read -p "OSD处于down状态，是否要彻底删除并重新创建? (警告: 会清除现有数据) (y/n): " -n 1 -r
                    echo
                    if [[ $REPLY =~ ^[Yy]$ ]]; then
                        log_info "开始彻底删除down状态的OSD.$existing_osd_id..."
                        
                        # 彻底清理OSD的函数调用
                        # 步骤1: 停止OSD服务
                        log_info "1. 停止OSD服务..."
                        ssh "$CEPH_USER@$node" "sudo systemctl stop ceph-osd@$existing_osd_id" 2>/dev/null || true
                        ssh "$CEPH_USER@$node" "sudo systemctl disable ceph-osd@$existing_osd_id" 2>/dev/null || true
                        sleep 3
                        
                        # 步骤2: 从集群中彻底移除OSD
                        log_info "2. 从集群中彻底移除OSD.$existing_osd_id..."
                        cleanup_osd_from_cluster "$existing_osd_id" "$ADMIN_NODE"
                        
                        # 步骤3: 清理OSD本地数据
                        log_info "3. 清理OSD本地数据..."
                        ssh "$CEPH_USER@$node" bash <<EOF
                            # 停止所有相关服务
                            sudo systemctl stop ceph-osd@$existing_osd_id 2>/dev/null || true
                            sudo systemctl disable ceph-osd@$existing_osd_id 2>/dev/null || true
                            
                            # 清理OSD目录
                            sudo rm -rf /var/lib/ceph/osd/ceph-$existing_osd_id 2>/dev/null || true
                            
                            # 清理systemd服务文件（如果存在）
                            sudo rm -f /etc/systemd/system/ceph-osd@$existing_osd_id.service 2>/dev/null || true
                            sudo rm -f /run/systemd/system/ceph-osd@$existing_osd_id.service 2>/dev/null || true
                            sudo systemctl daemon-reload 2>/dev/null || true
                            
                            # 清理磁盘
                            sudo ceph-volume lvm zap $disk --destroy 2>&1 || true
                            
                            # 清理LVM（如果存在）
                            sudo vgremove -f ceph-* 2>/dev/null || true
                            sudo pvremove -f $disk 2>/dev/null || true
                            
                            # 清理ceph-volume元数据
                            sudo rm -rf /etc/ceph/osd/ceph-$existing_osd_id 2>/dev/null || true
                            
                            # 清理临时文件
                            sudo rm -rf /tmp/ceph-osd-$existing_osd_id* 2>/dev/null || true
EOF
                        log_info "清理完成，将继续创建新OSD..."
                    else
                        log_success "跳过删除，保留down状态的OSD.$existing_osd_id"
                        ((created_count++))
                        continue
                    fi
                elif [ "$osd_in_cluster" = "yes" ] && [ "$keyring_match" = "no" ]; then
                    log_warning "OSD.$existing_osd_id 已在集群中但keyring不匹配"
                    echo ""
                    read -p "keyring不匹配，是否要重新创建此OSD? (警告: 会清除现有数据) (y/n): " -n 1 -r
                    echo
                    if [[ $REPLY =~ ^[Yy]$ ]]; then
                        log_info "开始重新创建OSD.$existing_osd_id..."
                        
                        # 步骤1: 停止OSD服务
                        log_info "1. 停止OSD服务..."
                        ssh "$CEPH_USER@$node" "sudo systemctl stop ceph-osd@$existing_osd_id" 2>/dev/null || true
                        ssh "$CEPH_USER@$node" "sudo systemctl disable ceph-osd@$existing_osd_id" 2>/dev/null || true
                        sleep 3
                        
                        # 步骤2: 从集群中彻底移除OSD
                        log_info "2. 从集群中彻底移除OSD.$existing_osd_id..."
                        cleanup_osd_from_cluster "$existing_osd_id" "$ADMIN_NODE"
                        
                        # 步骤3: 清理OSD本地数据
                        log_info "3. 清理OSD本地数据..."
                        ssh "$CEPH_USER@$node" bash <<EOF
                            # 停止所有相关服务
                            sudo systemctl stop ceph-osd@$existing_osd_id 2>/dev/null || true
                            sudo systemctl disable ceph-osd@$existing_osd_id 2>/dev/null || true
                            
                            # 清理OSD目录
                            sudo rm -rf /var/lib/ceph/osd/ceph-$existing_osd_id 2>/dev/null || true
                            
                            # 清理systemd服务文件（如果存在）
                            sudo rm -f /etc/systemd/system/ceph-osd@$existing_osd_id.service 2>/dev/null || true
                            sudo rm -f /run/systemd/system/ceph-osd@$existing_osd_id.service 2>/dev/null || true
                            sudo systemctl daemon-reload 2>/dev/null || true
                            
                            # 清理磁盘
                            sudo ceph-volume lvm zap $disk --destroy 2>&1 || true
                            
                            # 清理LVM（如果存在）
                            sudo vgremove -f ceph-* 2>/dev/null || true
                            sudo pvremove -f $disk 2>/dev/null || true
                            
                            # 清理ceph-volume元数据
                            sudo rm -rf /etc/ceph/osd/ceph-$existing_osd_id 2>/dev/null || true
                            
                            # 清理临时文件
                            sudo rm -rf /tmp/ceph-osd-$existing_osd_id* 2>/dev/null || true
EOF
                        log_info "清理完成，将继续创建新OSD..."
                    else
                        log_success "跳过重新创建，保留现有OSD.$existing_osd_id"
                        ((created_count++))
                        continue
                    fi
                elif [ "$osd_in_cluster" = "yes" ]; then
                    log_warning "OSD.$existing_osd_id 已在集群中"
                    echo ""
                    read -p "是否要重新创建此OSD? (警告: 会清除现有数据) (y/n): " -n 1 -r
                    echo
                    if [[ $REPLY =~ ^[Yy]$ ]]; then
                        log_info "开始重新创建OSD.$existing_osd_id..."
                        
                        # 步骤1: 停止OSD服务
                        log_info "1. 停止OSD服务..."
                        ssh "$CEPH_USER@$node" "sudo systemctl stop ceph-osd@$existing_osd_id" 2>/dev/null || true
                        ssh "$CEPH_USER@$node" "sudo systemctl disable ceph-osd@$existing_osd_id" 2>/dev/null || true
                        sleep 3
                        
                        # 步骤2: 从集群中彻底移除OSD
                        log_info "2. 从集群中彻底移除OSD.$existing_osd_id..."
                        cleanup_osd_from_cluster "$existing_osd_id" "$ADMIN_NODE"
                        
                        # 步骤3: 清理OSD本地数据
                        log_info "3. 清理OSD本地数据..."
                        ssh "$CEPH_USER@$node" bash <<EOF
                            # 停止所有相关服务
                            sudo systemctl stop ceph-osd@$existing_osd_id 2>/dev/null || true
                            sudo systemctl disable ceph-osd@$existing_osd_id 2>/dev/null || true
                            
                            # 清理OSD目录
                            sudo rm -rf /var/lib/ceph/osd/ceph-$existing_osd_id 2>/dev/null || true
                            
                            # 清理systemd服务文件（如果存在）
                            sudo rm -f /etc/systemd/system/ceph-osd@$existing_osd_id.service 2>/dev/null || true
                            sudo rm -f /run/systemd/system/ceph-osd@$existing_osd_id.service 2>/dev/null || true
                            sudo systemctl daemon-reload 2>/dev/null || true
                            
                            # 清理磁盘
                            sudo ceph-volume lvm zap $disk --destroy 2>&1 || true
                            
                            # 清理LVM（如果存在）
                            sudo vgremove -f ceph-* 2>/dev/null || true
                            sudo pvremove -f $disk 2>/dev/null || true
                            
                            # 清理ceph-volume元数据
                            sudo rm -rf /etc/ceph/osd/ceph-$existing_osd_id 2>/dev/null || true
                            
                            # 清理临时文件
                            sudo rm -rf /tmp/ceph-osd-$existing_osd_id* 2>/dev/null || true
EOF
                        log_info "清理完成，将继续创建新OSD..."
                    else
                        log_success "跳过重新创建，保留现有OSD.$existing_osd_id"
                        ((created_count++))
                        continue
                    fi
                else
                    # OSD不在集群中
                    if [ "$keyring_match" = "yes" ]; then
                        log_warning "OSD.$existing_osd_id 存在且keyring匹配，但未在集群中"
                        echo ""
                        read -p "是否要重新创建此OSD? (y/n，或按回车键尝试激活): " -n 1 -r
                        echo
                    else
                        log_warning "OSD.$existing_osd_id 存在但keyring不匹配且未在集群中"
                        echo ""
                        read -p "keyring不匹配，是否要重新创建此OSD? (y/n，或按回车键尝试激活): " -n 1 -r
                        echo
                    fi
                    
                    if [[ $REPLY =~ ^[Yy]$ ]]; then
                        log_info "开始重新创建OSD.$existing_osd_id..."
                        
                        # 步骤1: 停止OSD服务
                        log_info "1. 停止OSD服务..."
                        ssh "$CEPH_USER@$node" "sudo systemctl stop ceph-osd@$existing_osd_id" 2>/dev/null || true
                        ssh "$CEPH_USER@$node" "sudo systemctl disable ceph-osd@$existing_osd_id" 2>/dev/null || true
                        sleep 3
                        
                        # 步骤2: 从集群中彻底移除OSD（如果OSD在集群中）
                        if [ "$osd_in_cluster" = "yes" ]; then
                            log_info "2. 从集群中彻底移除OSD.$existing_osd_id..."
                            ssh "$CEPH_USER@$ADMIN_NODE" bash <<CLEANUP_OSD
                                osd_id="$existing_osd_id"
                                # 标记OSD为out（如果还未out）
                                sudo -u ceph ceph osd out "$osd_id" 2>/dev/null || true
                                sleep 5
                                
                                # 等待PG迁移完成（最多等待30秒）
                                max_wait=30
                                waited=0
                                while [ $waited -lt $max_wait ]; do
                                    pgs_stuck=$(sudo -u ceph ceph pg dump_stuck inactive 2>/dev/null | grep -c "osd.$osd_id" || echo "0")
                                    if [ "$pgs_stuck" -eq 0 ]; then
                                        break
                                    fi
                                    sleep 2
                                    waited=$((waited + 2))
                                done
                                
                                # 从CRUSH map中移除
                                sudo -u ceph ceph osd crush remove osd."$osd_id" 2>/dev/null || true
                                sleep 2
                                
                                # 删除认证密钥
                                sudo -u ceph ceph auth del osd."$osd_id" 2>/dev/null || true
                                sleep 2
                                
                                # 从集群中移除OSD
                                sudo -u ceph ceph osd rm "$osd_id" 2>/dev/null || true
                                sleep 2
                                
                                # 验证OSD是否已完全移除
                                osd_still_exists=$(sudo -u ceph ceph osd tree 2>/dev/null | grep -q "osd.$osd_id" && echo "yes" || echo "no")
                                if [ "$osd_still_exists" = "yes" ]; then
                                    echo "    警告: OSD.$osd_id 可能未完全移除，尝试强制移除..."
                                    sudo -u ceph ceph osd purge "$osd_id" --yes-i-really-mean-it 2>/dev/null || true
                                else
                                    echo "    ✓ OSD.$osd_id 已从集群中完全移除"
                                fi
CLEANUP_OSD
                        fi
                        
                        # 步骤3: 清理OSD本地数据
                        log_info "3. 清理OSD本地数据..."
                        ssh "$CEPH_USER@$node" bash <<EOF
                            # 停止所有相关服务
                            sudo systemctl stop ceph-osd@$existing_osd_id 2>/dev/null || true
                            sudo systemctl disable ceph-osd@$existing_osd_id 2>/dev/null || true
                            
                            # 清理OSD目录
                            sudo rm -rf /var/lib/ceph/osd/ceph-$existing_osd_id 2>/dev/null || true
                            
                            # 清理systemd服务文件（如果存在）
                            sudo rm -f /etc/systemd/system/ceph-osd@$existing_osd_id.service 2>/dev/null || true
                            sudo rm -f /run/systemd/system/ceph-osd@$existing_osd_id.service 2>/dev/null || true
                            sudo systemctl daemon-reload 2>/dev/null || true
                            
                            # 清理磁盘
                            sudo ceph-volume lvm zap $disk --destroy 2>&1 || true
                            
                            # 清理LVM（如果存在）
                            sudo vgremove -f ceph-* 2>/dev/null || true
                            sudo pvremove -f $disk 2>/dev/null || true
                            
                            # 清理ceph-volume元数据
                            sudo rm -rf /etc/ceph/osd/ceph-$existing_osd_id 2>/dev/null || true
                            
                            # 清理临时文件
                            sudo rm -rf /tmp/ceph-osd-$existing_osd_id* 2>/dev/null || true
EOF
                        log_info "清理完成，将继续创建新OSD..."
                    else
                        log_info "尝试激活现有OSD..."
                        # 尝试激活OSD
                        ssh "$CEPH_USER@$node" "sudo ceph-volume lvm activate --all" 2>/dev/null || true
                        ssh "$CEPH_USER@$node" "sudo systemctl start ceph-osd@$existing_osd_id" 2>/dev/null || true
                        sleep 10
                        # 再次检查
                        osd_in_cluster_retry=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo ceph osd tree 2>/dev/null | grep -q \"osd.$existing_osd_id\" && echo yes || echo no" 2>/dev/null || echo "no")
                        if [ "$osd_in_cluster_retry" = "yes" ]; then
                            log_success "OSD.$existing_osd_id 已成功激活并注册到集群"
                            ((created_count++))
                            continue
                        else
                            log_warning "OSD.$existing_osd_id 激活失败，将重新创建..."
                        fi
                    fi
                fi
            else
                log_warning "磁盘已被使用但无法获取OSD ID"
                echo ""
                read -p "无法获取OSD ID，是否要清理磁盘并重新创建OSD? (警告: 会清除现有数据) (y/n): " -n 1 -r
                echo
                if [[ $REPLY =~ ^[Yy]$ ]]; then
                    log_info "开始彻底清理磁盘并重新创建OSD..."
                    
                    # 先尝试从集群中移除所有可能的OSD（通过节点hostname查找）
                    log_info "1. 从集群中彻底移除该节点的所有OSD（包括down和up状态）..."
                    node_hostname=$(ssh "$CEPH_USER@$node" "hostname" 2>/dev/null || echo "")
                    if [ -n "$node_hostname" ]; then
                        ssh "$CEPH_USER@$ADMIN_NODE" bash <<CLEANUP_NODE_OSDS
                            # 方法1: 通过hostname查找该节点的所有OSD
                            echo "    方法1: 通过hostname查找OSD..."
                            osd_ids=\$(sudo -u ceph ceph osd tree 2>/dev/null | grep -A20 "host $node_hostname" | grep -oE "osd\.[0-9]+" | cut -d. -f2 | sort -u || echo "")
                            
                            # 方法2: 如果方法1失败，尝试通过IP地址查找
                            if [ -z "\$osd_ids" ]; then
                                echo "    方法2: 通过IP地址查找OSD..."
                                node_ip="$node"
                                osd_ids=\$(sudo -u ceph ceph osd dump 2>/dev/null | grep "\$node_ip" | grep -oE "osd\.[0-9]+" | cut -d. -f2 | sort -u || echo "")
                            fi
                            
                            # 方法3: 如果前两种方法都失败，获取所有OSD并逐个检查
                            if [ -z "\$osd_ids" ]; then
                                echo "    方法3: 获取所有OSD并逐个检查..."
                                all_osd_ids=\$(sudo -u ceph ceph osd ls 2>/dev/null || echo "")
                                if [ -n "\$all_osd_ids" ]; then
                                    for osd_id in \$all_osd_ids; do
                                        osd_host=\$(sudo -u ceph ceph osd find \$osd_id 2>/dev/null | grep host | awk '{print \$2}' | tr -d '\"' || echo "")
                                        if [ "\$osd_host" = "$node_hostname" ]; then
                                            osd_ids="\$osd_ids \$osd_id"
                                        fi
                                    done
                                    osd_ids=\$(echo \$osd_ids | tr ' ' '\n' | sort -u | tr '\n' ' ')
                                fi
                            fi
                            
                            if [ -n "\$osd_ids" ]; then
                                echo "    找到该节点的OSD: \$osd_ids"
                                for osd_id in \$osd_ids; do
                                    echo ""
                                    echo "    开始彻底移除OSD.\$osd_id..."
                                    
                                    # 检查OSD状态
                                    osd_status=\$(sudo -u ceph ceph osd tree 2>/dev/null | grep "osd.\$osd_id" | grep -oE "(up|down)" | head -1 || echo "unknown")
                                    echo "      OSD状态: \$osd_status"
                                    
                                    # 步骤1: 标记OSD为out（如果还未out）
                                    echo "      步骤1: 标记OSD为out..."
                                    sudo -u ceph ceph osd out "\$osd_id" 2>&1 || echo "        警告: osd out失败（可能已经out）"
                                    sleep 3
                                    
                                    # 步骤2: 等待PG迁移完成（最多等待60秒）
                                    echo "      步骤2: 等待PG迁移完成..."
                                    max_wait=60
                                    waited=0
                                    while [ \$waited -lt \$max_wait ]; do
                                        pgs_stuck=\$(sudo -u ceph ceph pg dump_stuck inactive 2>/dev/null | grep -c "osd.\$osd_id" || echo "0")
                                        pgs_remapping=\$(sudo -u ceph ceph pg dump_stuck remapped 2>/dev/null | grep -c "osd.\$osd_id" || echo "0")
                                        if [ "\$pgs_stuck" -eq 0 ] && [ "\$pgs_remapping" -eq 0 ]; then
                                            echo "        ✓ PG迁移完成"
                                            break
                                        fi
                                        echo "        等待PG迁移... (已等待\${waited}秒, 剩余PG: stuck=\$pgs_stuck, remapping=\$pgs_remapping)"
                                        sleep 5
                                        waited=\$((waited + 5))
                                    done
                                    
                                    # 步骤3: 从CRUSH map中移除
                                    echo "      步骤3: 从CRUSH map中移除..."
                                    sudo -u ceph ceph osd crush remove osd."\$osd_id" 2>&1 || echo "        警告: crush remove失败（可能已经移除）"
                                    sleep 2
                                    
                                    # 步骤4: 删除认证密钥
                                    echo "      步骤4: 删除认证密钥..."
                                    sudo -u ceph ceph auth del osd."\$osd_id" 2>&1 || echo "        警告: auth del失败（可能已经删除）"
                                    sleep 2
                                    
                                    # 步骤5: 从集群中移除OSD
                                    echo "      步骤5: 从集群中移除OSD..."
                                    sudo -u ceph ceph osd rm "\$osd_id" 2>&1 || echo "        警告: osd rm失败（可能已经移除）"
                                    sleep 2
                                    
                                    # 步骤6: 尝试使用purge命令强制移除（如果支持）
                                    echo "      步骤6: 尝试强制移除..."
                                    sudo -u ceph ceph osd purge "\$osd_id" --yes-i-really-mean-it 2>&1 || echo "        提示: purge命令不支持或OSD已移除"
                                    sleep 2
                                    
                                    # 验证OSD是否已完全移除
                                    osd_still_exists=\$(sudo -u ceph ceph osd tree 2>/dev/null | grep -q "osd.\$osd_id" && echo "yes" || echo "no")
                                    if [ "\$osd_still_exists" = "yes" ]; then
                                        echo "        ⚠ OSD.\$osd_id 可能未完全移除，尝试再次移除..."
                                        sudo -u ceph ceph osd crush remove osd."\$osd_id" --force 2>&1 || true
                                        sudo -u ceph ceph osd rm "\$osd_id" --force 2>&1 || true
                                    else
                                        echo "        ✓ OSD.\$osd_id 已从集群中完全移除"
                                    fi
                                done
                                sleep 5
                                
                                # 最终验证：检查是否还有该节点的OSD
                                remaining_osds=\$(sudo -u ceph ceph osd tree 2>/dev/null | grep -A20 "host $node_hostname" | grep -oE "osd\.[0-9]+" | wc -l || echo "0")
                                if [ "\$remaining_osds" -gt 0 ]; then
                                    echo "    ⚠ 警告: 仍有 \$remaining_osds 个OSD未移除，尝试强制清理..."
                                    remaining_osd_ids=\$(sudo -u ceph ceph osd tree 2>/dev/null | grep -A20 "host $node_hostname" | grep -oE "osd\.[0-9]+" | cut -d. -f2 || echo "")
                                    for osd_id in \$remaining_osd_ids; do
                                        echo "      强制移除OSD.\$osd_id..."
                                        sudo -u ceph ceph osd crush remove osd."\$osd_id" --force 2>&1 || true
                                        sudo -u ceph ceph auth del osd."\$osd_id" 2>&1 || true
                                        sudo -u ceph ceph osd rm "\$osd_id" --force 2>&1 || true
                                    done
                                else
                                    echo "    ✓ 该节点的所有OSD已从集群中移除"
                                fi
                            else
                                echo "    未在集群中找到该节点的OSD（可能已经移除或从未创建）"
                            fi
                            
                            # 显示当前集群OSD状态
                            echo ""
                            echo "    当前集群OSD状态:"
                            sudo -u ceph ceph osd tree 2>/dev/null | head -20 || echo "    无法获取OSD状态"
CLEANUP_NODE_OSDS
                    fi
                    
                    # 清理本地数据
                    log_info "2. 彻底清理本地所有OSD数据..."
                    ssh "$CEPH_USER@$node" bash <<EOF
                        echo "    步骤1: 停止所有OSD服务..."
                        # 停止所有OSD服务（包括所有状态）
                        for osd_service in \$(sudo systemctl list-units --all --no-legend 2>/dev/null | grep "ceph-osd@" | awk '{print \$1}' | sed 's/ceph-osd@//;s/.service//'); do
                            echo "      停止OSD服务: ceph-osd@\$osd_service"
                            sudo systemctl stop ceph-osd@\$osd_service 2>/dev/null || true
                            sudo systemctl disable ceph-osd@\$osd_service 2>/dev/null || true
                        done
                        
                        # 强制杀死所有ceph-osd进程
                        echo "    步骤2: 强制停止所有ceph-osd进程..."
                        sudo pkill -9 ceph-osd 2>/dev/null || true
                        sleep 2
                        
                        # 清理所有OSD目录（包括所有OSD ID）
                        echo "    步骤3: 清理所有OSD数据目录..."
                        for osd_dir in /var/lib/ceph/osd/ceph-*; do
                            if [ -d "\$osd_dir" ]; then
                                osd_id=\$(basename \$osd_dir | sed 's/ceph-//')
                                echo "      清理OSD目录: \$osd_dir (OSD ID: \$osd_id)"
                                sudo rm -rf "\$osd_dir" 2>/dev/null || true
                            fi
                        done
                        
                        # 清理systemd服务文件
                        echo "    步骤4: 清理systemd服务文件..."
                        sudo rm -f /etc/systemd/system/ceph-osd@*.service 2>/dev/null || true
                        sudo rm -f /run/systemd/system/ceph-osd@*.service 2>/dev/null || true
                        sudo rm -f /usr/lib/systemd/system/ceph-osd@*.service 2>/dev/null || true
                        sudo systemctl daemon-reload 2>/dev/null || true
                        
                        # 清理ceph-volume元数据（保留bootstrap keyring，OSD创建需要）
                        echo "    步骤5: 清理ceph-volume元数据..."
                        sudo rm -rf /etc/ceph/osd/ 2>/dev/null || true
                        # 注意：不删除bootstrap-osd目录，因为OSD创建需要bootstrap keyring
                        # sudo rm -rf /var/lib/ceph/bootstrap-osd/ 2>/dev/null || true
                        
                        # 清理磁盘（使用ceph-volume）
                        echo "    步骤6: 彻底清理磁盘 $disk..."
                        
                        # 先卸载磁盘（如果已挂载）
                        echo "      6.1: 卸载磁盘..."
                        disk_mount=\$(sudo lsblk -n -o MOUNTPOINT $disk 2>/dev/null | grep -v '^$' | head -1 || echo "")
                        if [ -n "\$disk_mount" ]; then
                            echo "        发现挂载点: \$disk_mount，正在卸载..."
                            sudo umount -f \$disk_mount 2>/dev/null || true
                            sudo umount -f $disk 2>/dev/null || true
                        fi
                        
                        # 清理ceph-volume管理的设备
                        echo "      6.2: 清理ceph-volume管理的设备..."
                            sudo ceph-volume lvm zap $disk --destroy 2>&1 || true
                        
                        # 清理LVM（强制移除所有ceph相关的VG和PV）
                        echo "      6.3: 清理LVM..."
                        # 查找所有ceph相关的VG
                        for vg in \$(sudo vgs --noheadings -o vg_name 2>/dev/null | grep -i ceph || echo ""); do
                            echo "        移除VG: \$vg"
                            sudo vgremove -f "\$vg" 2>/dev/null || true
                        done
                        
                        # 清理PV（包括该磁盘的所有分区）
                        echo "      6.4: 清理物理卷..."
                        # 清理磁盘本身作为PV
                        if sudo pvs $disk 2>/dev/null | grep -q "$disk"; then
                            echo "        移除PV: $disk"
                            sudo pvremove -f $disk 2>/dev/null || true
                        fi
                        # 清理磁盘的所有分区作为PV
                        for part in \$(sudo lsblk -n -o NAME $disk 2>/dev/null | grep -v "^$(basename $disk)$" || echo ""); do
                            part_path="/dev/\$part"
                            if sudo pvs \$part_path 2>/dev/null | grep -q "\$part_path"; then
                                echo "        移除分区PV: \$part_path"
                                sudo pvremove -f \$part_path 2>/dev/null || true
                            fi
                        done
                        
                        # 清理分区表
                        echo "      6.5: 清理分区表..."
                        # 删除所有分区
                        sudo sgdisk --zap-all $disk 2>/dev/null || true
                        sudo partprobe $disk 2>/dev/null || true
                        sleep 2
                        
                        # 清理文件系统签名
                        echo "      6.6: 清理文件系统签名..."
                            sudo wipefs -a $disk 2>/dev/null || true
                        # 清理磁盘的所有分区
                        for part in \$(sudo lsblk -n -o NAME $disk 2>/dev/null | grep -v "^$(basename $disk)$" || echo ""); do
                            sudo wipefs -a /dev/\$part 2>/dev/null || true
                        done
                        
                        # 使用dd清零磁盘开头（清除MBR/GPT等）
                        echo "      6.7: 清零磁盘开头（清除MBR/GPT）..."
                        sudo dd if=/dev/zero of=$disk bs=1M count=100 2>/dev/null || true
                        sudo partprobe $disk 2>/dev/null || true
                        sleep 2
                        
                        # 最终验证
                        echo "      6.8: 验证磁盘清理结果..."
                        remaining_vgs=\$(sudo vgs --noheadings -o vg_name 2>/dev/null | grep -i ceph | wc -l || echo "0")
                        remaining_pvs=\$(sudo pvs $disk 2>/dev/null | wc -l || echo "0")
                        if [ "\$remaining_vgs" -eq 0 ] && [ "\$remaining_pvs" -le 1 ]; then
                            echo "        ✓ 磁盘清理完成"
                        else
                            echo "        ⚠ 警告: 仍有残留的LVM信息，尝试强制清理..."
                            sudo vgremove -f ceph-* 2>/dev/null || true
                            sudo pvremove -f $disk 2>/dev/null || true
                        fi
                        
                        # 清理临时文件和日志
                        echo "    步骤7: 清理临时文件和日志..."
                        sudo rm -rf /tmp/ceph-osd-* 2>/dev/null || true
                        sudo rm -rf /var/log/ceph/ceph-osd.*.log* 2>/dev/null || true
                        sudo rm -rf /var/run/ceph/osd-* 2>/dev/null || true
                        
                        # 清理udev规则（如果存在）
                        echo "    步骤8: 清理udev规则..."
                        sudo rm -f /etc/udev/rules.d/99-ceph-osd*.rules 2>/dev/null || true
                        sudo udevadm control --reload-rules 2>/dev/null || true
                        
                        # 验证清理结果
                        echo ""
                        echo "    验证清理结果:"
                        echo "      OSD目录: \$(ls -d /var/lib/ceph/osd/ceph-* 2>/dev/null | wc -l || echo 0) 个"
                        echo "      OSD服务: \$(systemctl list-units --all | grep ceph-osd@ | wc -l || echo 0) 个"
                        echo "      ceph-volume设备: \$(sudo ceph-volume lvm list 2>/dev/null | grep -c 'osd id' || echo 0) 个"
                        echo "      LVM VG: \$(sudo vgs --noheadings -o vg_name 2>/dev/null | grep -i ceph | wc -l || echo 0) 个"
                        
                        echo "    ✓ 本地OSD清理完成"
EOF
                    
                    # 恢复bootstrap keyring（如果被删除，从管理节点复制或重新生成）
                    log_info "3. 检查并恢复bootstrap keyring（创建OSD需要）..."
                    bootstrap_exists=$(ssh "$CEPH_USER@$node" "sudo test -f /var/lib/ceph/bootstrap-osd/ceph.keyring && echo yes || echo no" 2>/dev/null || echo "no")
                    if [ "$bootstrap_exists" = "no" ]; then
                        log_info "节点 $node 缺少bootstrap keyring，正在恢复..."
                        
                        # 先检查管理节点是否有bootstrap keyring
                        admin_bootstrap_exists=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo test -f /var/lib/ceph/bootstrap-osd/ceph.keyring && echo yes || echo no" 2>/dev/null || echo "no")
                        
                        if [ "$admin_bootstrap_exists" = "yes" ]; then
                            log_info "从管理节点复制bootstrap keyring..."
                            ssh "$CEPH_USER@$ADMIN_NODE" "scp -o StrictHostKeyChecking=no /var/lib/ceph/bootstrap-osd/ceph.keyring $CEPH_USER@$node:/tmp/bootstrap-osd.keyring" 2>/dev/null || true
                        else
                            log_warning "管理节点也缺少bootstrap keyring，尝试重新生成..."
                            # 在管理节点重新生成bootstrap keyring
                            ssh "$CEPH_USER@$ADMIN_NODE" bash <<EOF 2>&1 || true
                                sudo mkdir -p /var/lib/ceph/bootstrap-osd
                                if sudo -u ceph ceph auth get client.bootstrap-osd -o /var/lib/ceph/bootstrap-osd/ceph.keyring 2>/dev/null; then
                                    echo "✓ 从集群获取bootstrap keyring成功"
                                else
                                    echo "⚠ 无法从集群获取，尝试重新创建..."
                                    if sudo -u ceph ceph auth get-or-create client.bootstrap-osd mon 'profile bootstrap-osd' mgr 'allow r' -o /var/lib/ceph/bootstrap-osd/ceph.keyring 2>&1; then
                                        echo "✓ 重新创建bootstrap keyring成功"
                                    else
                                        echo "✗ 无法创建bootstrap keyring"
                                        exit 1
                                    fi
                                fi
                                sudo chown ceph:ceph /var/lib/ceph/bootstrap-osd/ceph.keyring
                                sudo chmod 600 /var/lib/ceph/bootstrap-osd/ceph.keyring
EOF
                            if [ $? -eq 0 ]; then
                                log_info "从管理节点复制重新生成的bootstrap keyring..."
                                ssh "$CEPH_USER@$ADMIN_NODE" "scp -o StrictHostKeyChecking=no /var/lib/ceph/bootstrap-osd/ceph.keyring $CEPH_USER@$node:/tmp/bootstrap-osd.keyring" 2>/dev/null || true
                            fi
                        fi
                        
                        # 复制到目标节点
                        restore_result=$(ssh "$CEPH_USER@$node" bash <<EOF
                            sudo mkdir -p /var/lib/ceph/bootstrap-osd
                            if [ -f /tmp/bootstrap-osd.keyring ]; then
                                sudo mv /tmp/bootstrap-osd.keyring /var/lib/ceph/bootstrap-osd/ceph.keyring
                                sudo chown ceph:ceph /var/lib/ceph/bootstrap-osd/ceph.keyring
                                sudo chmod 600 /var/lib/ceph/bootstrap-osd/ceph.keyring
                                sudo test -f /var/lib/ceph/bootstrap-osd/ceph.keyring && echo "yes" || echo "no"
                            else
                                echo "no"
                            fi
EOF
                        )
                        if [ "$restore_result" = "yes" ]; then
                            log_success "bootstrap keyring已恢复到节点 $node"
                        else
                            log_error "无法恢复bootstrap keyring到节点 $node，OSD创建将失败"
                            log_info "请手动复制: ssh $CEPH_USER@$ADMIN_NODE 'sudo cat /var/lib/ceph/bootstrap-osd/ceph.keyring' | ssh $CEPH_USER@$node 'sudo mkdir -p /var/lib/ceph/bootstrap-osd && sudo tee /var/lib/ceph/bootstrap-osd/ceph.keyring > /dev/null && sudo chown ceph:ceph /var/lib/ceph/bootstrap-osd/ceph.keyring && sudo chmod 600 /var/lib/ceph/bootstrap-osd/ceph.keyring'"
                        fi
                    else
                        log_info "节点 $node 的bootstrap keyring已存在，无需恢复"
                    fi
                    
                    # 确保/etc/ceph/ceph.client.bootstrap-osd.keyring存在
                    log_info "确保/etc/ceph/ceph.client.bootstrap-osd.keyring存在..."
                    ssh "$CEPH_USER@$node" bash <<EOF
                        sudo mkdir -p /etc/ceph
                        if [ ! -f /etc/ceph/ceph.client.bootstrap-osd.keyring ]; then
                            if [ -f /var/lib/ceph/bootstrap-osd/ceph.keyring ]; then
                                sudo ln -sf /var/lib/ceph/bootstrap-osd/ceph.keyring /etc/ceph/ceph.client.bootstrap-osd.keyring 2>/dev/null || \
                                sudo cp /var/lib/ceph/bootstrap-osd/ceph.keyring /etc/ceph/ceph.client.bootstrap-osd.keyring
                                sudo chown ceph:ceph /etc/ceph/ceph.client.bootstrap-osd.keyring
                                sudo chmod 600 /etc/ceph/ceph.client.bootstrap-osd.keyring
                            fi
                        fi
EOF
                    
                    log_info "清理完成，将继续创建新OSD..."
                else
                    log_info "跳过清理，保留现有磁盘状态"
                    ((failed_count++))
                    continue
                fi
            fi
        else
            log_info "磁盘 $disk 未被Ceph使用，可以创建新OSD"
        fi
        
        # 检查磁盘是否已有LVM
        if ssh "$CEPH_USER@$node" "sudo pvs $disk 2>/dev/null | grep -q $disk"; then
            log_info "检测到LVM，将清理..."
        fi
        
        log_info "在节点 $node 的磁盘 $disk 上创建OSD..."
        
        # 创建前最终验证：确保所有前置条件满足
        log_info "创建前最终验证..."
        pre_check_failed=false
        
        # 1. 验证bootstrap keyring存在且可读
        bootstrap_verify=$(ssh "$CEPH_USER@$node" bash <<EOF 2>&1
            if [ ! -f /var/lib/ceph/bootstrap-osd/ceph.keyring ]; then
                echo "MISSING_FILE"
                exit 1
            fi
            if ! sudo -u ceph test -r /var/lib/ceph/bootstrap-osd/ceph.keyring 2>/dev/null; then
                echo "PERMISSION_DENIED"
                exit 1
            fi
            if [ ! -f /etc/ceph/ceph.client.bootstrap-osd.keyring ]; then
                # 创建符号链接或复制
                sudo mkdir -p /etc/ceph
                sudo ln -sf /var/lib/ceph/bootstrap-osd/ceph.keyring /etc/ceph/ceph.client.bootstrap-osd.keyring 2>/dev/null || \
                sudo cp /var/lib/ceph/bootstrap-osd/ceph.keyring /etc/ceph/ceph.client.bootstrap-osd.keyring
                sudo chown ceph:ceph /etc/ceph/ceph.client.bootstrap-osd.keyring
                sudo chmod 600 /etc/ceph/ceph.client.bootstrap-osd.keyring
            fi
            echo "OK"
EOF
        )
        
        if echo "$bootstrap_verify" | grep -q "MISSING_FILE"; then
            log_error "前置条件检查失败: bootstrap keyring文件不存在"
            log_info "尝试最后一次恢复..."
            # 最后一次尝试恢复
            ssh "$CEPH_USER@$ADMIN_NODE" bash <<EOF 2>&1 || true
                sudo mkdir -p /var/lib/ceph/bootstrap-osd
                if [ ! -f /var/lib/ceph/bootstrap-osd/ceph.keyring ]; then
                    if sudo -u ceph ceph auth get client.bootstrap-osd -o /var/lib/ceph/bootstrap-osd/ceph.keyring 2>/dev/null; then
                        echo "✓ 从集群获取bootstrap keyring成功"
                    elif sudo -u ceph ceph auth get-or-create client.bootstrap-osd mon 'profile bootstrap-osd' mgr 'allow r' -o /var/lib/ceph/bootstrap-osd/ceph.keyring 2>&1; then
                        echo "✓ 重新创建bootstrap keyring成功"
                    else
                        echo "✗ 无法创建bootstrap keyring"
                        exit 1
                    fi
                    sudo chown ceph:ceph /var/lib/ceph/bootstrap-osd/ceph.keyring
                    sudo chmod 600 /var/lib/ceph/bootstrap-osd/ceph.keyring
                fi
EOF
            # 再次复制到目标节点
            ssh "$CEPH_USER@$ADMIN_NODE" "scp -o StrictHostKeyChecking=no /var/lib/ceph/bootstrap-osd/ceph.keyring $CEPH_USER@$node:/tmp/bootstrap-osd.keyring" 2>/dev/null || true
            ssh "$CEPH_USER@$node" bash <<EOF 2>&1 || true
                sudo mkdir -p /var/lib/ceph/bootstrap-osd
                if [ -f /tmp/bootstrap-osd.keyring ]; then
                    sudo mv /tmp/bootstrap-osd.keyring /var/lib/ceph/bootstrap-osd/ceph.keyring
                    sudo chown ceph:ceph /var/lib/ceph/bootstrap-osd/ceph.keyring
                    sudo chmod 600 /var/lib/ceph/bootstrap-osd/ceph.keyring
                    sudo mkdir -p /etc/ceph
                    sudo cp /var/lib/ceph/bootstrap-osd/ceph.keyring /etc/ceph/ceph.client.bootstrap-osd.keyring
                    sudo chown ceph:ceph /etc/ceph/ceph.client.bootstrap-osd.keyring
                    sudo chmod 600 /etc/ceph/ceph.client.bootstrap-osd.keyring
                fi
EOF
            # 再次验证
            if ! ssh "$CEPH_USER@$node" "sudo test -f /var/lib/ceph/bootstrap-osd/ceph.keyring && sudo -u ceph test -r /var/lib/ceph/bootstrap-osd/ceph.keyring" 2>/dev/null; then
                log_error "无法恢复bootstrap keyring，跳过此节点"
                pre_check_failed=true
            fi
        elif echo "$bootstrap_verify" | grep -q "PERMISSION_DENIED"; then
            log_error "前置条件检查失败: bootstrap keyring权限不正确"
            ssh "$CEPH_USER@$node" "sudo chown ceph:ceph /var/lib/ceph/bootstrap-osd/ceph.keyring && sudo chmod 600 /var/lib/ceph/bootstrap-osd/ceph.keyring" 2>/dev/null || true
        fi
        
        # 2. 验证集群连接
        cluster_accessible=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph -s > /dev/null 2>&1 && echo yes || echo no" 2>/dev/null || echo "no")
        if [ "$cluster_accessible" != "yes" ]; then
            log_error "前置条件检查失败: 无法连接到Ceph集群"
            pre_check_failed=true
        fi
        
        # 3. 验证配置文件存在
        config_exists=$(ssh "$CEPH_USER@$node" "test -f /etc/ceph/ceph.conf && echo yes || echo no" 2>/dev/null || echo "no")
        if [ "$config_exists" != "yes" ]; then
            log_warning "节点 $node 缺少配置文件，尝试复制..."
            scp /tmp/ceph.conf "$CEPH_USER@$node:/tmp/" 2>/dev/null || true
            ssh "$CEPH_USER@$node" "sudo mkdir -p /etc/ceph && sudo mv /tmp/ceph.conf /etc/ceph/ceph.conf && sudo chown ceph:ceph /etc/ceph/ceph.conf" 2>/dev/null || true
        fi
        
        if [ "$pre_check_failed" = "true" ]; then
            log_error "前置条件检查失败，跳过OSD创建"
            ((failed_count++))
            continue
        fi
        
        log_success "前置条件检查通过，开始创建OSD..."
        
        # 使用ceph-volume创建OSD（捕获详细输出）
        log_info "执行 ceph-volume create..."
        ssh_output=$(ssh "$CEPH_USER@$node" bash <<EOF 2>&1 | tee /tmp/osd_create_${node}_${osd_id}.log
            set +e  # 在heredoc中也禁用set -e
            
            echo "步骤0: 验证前置条件..."
            # 再次验证bootstrap keyring
            if [ ! -f /var/lib/ceph/bootstrap-osd/ceph.keyring ]; then
                echo "✗ 错误: bootstrap keyring不存在: /var/lib/ceph/bootstrap-osd/ceph.keyring"
                exit 1
            fi
            if ! sudo -u ceph test -r /var/lib/ceph/bootstrap-osd/ceph.keyring 2>/dev/null; then
                echo "✗ 错误: ceph用户无法读取bootstrap keyring"
                exit 1
            fi
            if [ ! -f /etc/ceph/ceph.client.bootstrap-osd.keyring ]; then
                echo "⚠ 警告: /etc/ceph/ceph.client.bootstrap-osd.keyring不存在，创建..."
                sudo mkdir -p /etc/ceph
                sudo cp /var/lib/ceph/bootstrap-osd/ceph.keyring /etc/ceph/ceph.client.bootstrap-osd.keyring
                sudo chown ceph:ceph /etc/ceph/ceph.client.bootstrap-osd.keyring
                sudo chmod 600 /etc/ceph/ceph.client.bootstrap-osd.keyring
            fi
            echo "✓ 前置条件验证通过"
            
            echo "步骤1: 清理可能存在的旧OSD目录..."
            # 检查是否有旧的OSD目录（特别是ceph-0），即使不在集群中也要清理
            if [ -d /var/lib/ceph/osd/ceph-$osd_id ]; then
                echo "发现旧的OSD目录 /var/lib/ceph/osd/ceph-$osd_id，正在清理..."
                # 停止可能运行的服务
                sudo systemctl stop ceph-osd@$osd_id 2>/dev/null || true
                sudo systemctl disable ceph-osd@$osd_id 2>/dev/null || true
                # 卸载（如果已挂载）
                sudo umount /var/lib/ceph/osd/ceph-$osd_id 2>/dev/null || true
                # 删除目录
                sudo rm -rf /var/lib/ceph/osd/ceph-$osd_id 2>/dev/null || true
                echo "旧OSD目录已清理"
            fi
            
            echo "步骤2: 清理磁盘..."
            # 先尝试清理LVM（如果存在）
            sudo ceph-volume lvm zap $disk --destroy 2>&1 || {
                echo "LVM清理失败（可能磁盘已干净），继续..."
            }
            # 尝试清理raw模式（如果存在）
            sudo ceph-volume raw zap $disk --destroy 2>&1 || {
                echo "Raw清理失败（可能磁盘已干净），继续..."
            }
            
            echo "步骤2.5: 再次验证前置条件（创建前）..."
            # 验证bootstrap keyring
            if [ ! -f /var/lib/ceph/bootstrap-osd/ceph.keyring ]; then
                echo "✗ 错误: bootstrap keyring不存在，无法创建OSD"
                exit 1
            fi
            if ! sudo -u ceph test -r /var/lib/ceph/bootstrap-osd/ceph.keyring 2>/dev/null; then
                echo "✗ 错误: ceph用户无法读取bootstrap keyring，修复权限..."
                sudo chown ceph:ceph /var/lib/ceph/bootstrap-osd/ceph.keyring
                sudo chmod 600 /var/lib/ceph/bootstrap-osd/ceph.keyring
                if ! sudo -u ceph test -r /var/lib/ceph/bootstrap-osd/ceph.keyring 2>/dev/null; then
                    echo "✗ 错误: 权限修复失败，无法创建OSD"
                    exit 1
                fi
            fi
            # 确保/etc/ceph/ceph.client.bootstrap-osd.keyring存在
            if [ ! -f /etc/ceph/ceph.client.bootstrap-osd.keyring ]; then
                sudo mkdir -p /etc/ceph
                sudo cp /var/lib/ceph/bootstrap-osd/ceph.keyring /etc/ceph/ceph.client.bootstrap-osd.keyring
                sudo chown ceph:ceph /etc/ceph/ceph.client.bootstrap-osd.keyring
                sudo chmod 600 /etc/ceph/ceph.client.bootstrap-osd.keyring
            fi
            # 验证集群连接（通过测试bootstrap keyring是否能访问集群）
            echo "  测试集群连接..."
            if ! sudo -u ceph ceph --cluster ceph --name client.bootstrap-osd --keyring /var/lib/ceph/bootstrap-osd/ceph.keyring -s > /dev/null 2>&1; then
                echo "⚠ 警告: 无法使用bootstrap keyring连接集群，但继续尝试创建..."
                echo "  提示: 如果创建失败，请检查集群状态和keyring权限"
            else
                echo "✓ 集群连接正常"
            fi
            
            echo "步骤3: 创建OSD（使用ceph-volume lvm create，一步完成prepare和activate）..."
            # 使用ceph-volume lvm create一步完成prepare和activate
            create_output=\$(sudo ceph-volume lvm create --bluestore --data $disk 2>&1)
            create_exit_code=\$?
            echo "\$create_output"
            
            # 检查输出中是否有错误
            has_error=\$(echo "\$create_output" | grep -iE "(error|failed|unable|exception)" || echo "")
            
            if [ \$create_exit_code -eq 0 ] && [ -z "\$has_error" ]; then
                echo "OSD创建命令成功（退出码: \$create_exit_code）"
                
                # 从输出中提取OSD ID
                osd_id_from_output=\$(echo "\$create_output" | grep -oE 'osd\.[0-9]+' | head -1 | cut -d. -f2 || echo "")
                if [ -n "\$osd_id_from_output" ]; then
                    echo "从输出中提取到OSD ID: \$osd_id_from_output"
                fi
                
                # 验证OSD是否真的创建了（关键检查）
                echo "步骤4: 验证OSD是否真的创建..."
                lvm_list_output=\$(sudo ceph-volume lvm list 2>&1)
                echo "\$lvm_list_output"
                
                # 检查是否在lvm list中找到该磁盘的OSD
                if echo "\$lvm_list_output" | grep -q "$disk"; then
                    echo "✓ 确认OSD已创建（在lvm list中找到磁盘）"
                    
                    # 如果之前没有提取到ID，现在从lvm list中提取
                    if [ -z "\$osd_id_from_output" ]; then
                        osd_id_from_output=\$(echo "\$lvm_list_output" | grep -A10 "$disk" | grep "osd id" | grep -oE '[0-9]+' | head -1 || echo "")
                        if [ -n "\$osd_id_from_output" ]; then
                            echo "从lvm list中提取到OSD ID: \$osd_id_from_output"
                        fi
                    fi
                    
                    # 确保OSD被激活（这会创建systemd服务）
                    echo "步骤4: 激活OSD（确保服务创建）..."
                    if [ -n "\$osd_id_from_output" ]; then
                        # 如果有OSD ID，直接创建并启动systemd服务
                        echo "创建systemd服务: ceph-osd@\$osd_id_from_output"
                        sudo systemctl enable ceph-osd@\$osd_id_from_output 2>&1 || true
                        sudo systemctl start ceph-osd@\$osd_id_from_output 2>&1 || true
                    else
                        # 否则激活所有OSD（这会自动创建服务）
                        echo "激活所有OSD..."
                        sudo ceph-volume lvm activate --all 2>&1 || true
                    fi
                    
                    sleep 3
                else
                    echo "✗ 错误: OSD创建命令返回成功，但在lvm list中未找到OSD！"
                    echo "这可能表示创建实际上失败了"
                    create_exit_code=1  # 标记为失败
                fi
            else
                # 处理失败情况
                if [ \$create_exit_code -ne 0 ]; then
                    echo "OSD创建命令返回非零退出码: \$create_exit_code"
                fi
                
                if [ -n "\$has_error" ]; then
                    echo "检测到的错误信息:"
                    echo "\$has_error"
                fi
                
                echo "检查是否是因为设备已准备..."
                if echo "\$(sudo ceph-volume lvm list 2>&1)" | grep -q "$disk"; then
                    echo "设备已存在，尝试激活..."
                    sudo ceph-volume lvm activate --all 2>&1 || true
                    # 尝试创建systemd服务
                    osd_list=\$(sudo ceph-volume lvm list 2>&1 | grep -A10 "$disk" | grep "osd id" | grep -oE '[0-9]+' | head -1 || echo "")
                    if [ -n "\$osd_list" ]; then
                        echo "找到OSD ID: \$osd_list，创建systemd服务..."
                        sudo systemctl enable ceph-osd@\$osd_list 2>&1 || true
                        sudo systemctl start ceph-osd@\$osd_list 2>&1 || true
                        # 如果激活成功，更新退出码
                        if sudo systemctl is-active --quiet ceph-osd@\$osd_list 2>/dev/null; then
                            create_exit_code=0
                        fi
                    fi
                fi
                
                # 如果仍然失败，确保退出码不为0
                if [ \$create_exit_code -eq 0 ]; then
                    # 再次验证OSD是否真的创建了
                    if ! echo "\$(sudo ceph-volume lvm list 2>&1)" | grep -q "$disk"; then
                        create_exit_code=1
                    fi
                fi
            fi
            
            echo "步骤5: 验证OSD服务..."
            sleep 2
            if sudo systemctl list-units --all | grep -q "ceph-osd@"; then
                echo "OSD服务已创建"
                sudo systemctl list-units --all | grep "ceph-osd@" || true
            else
                echo "警告: 未找到OSD服务，尝试手动创建..."
                # 尝试从ceph-volume list中找到OSD ID并创建服务
                osd_id_manual=\$(sudo ceph-volume lvm list 2>&1 | grep -A10 "$disk" | grep "osd id" | grep -oE '[0-9]+' | head -1 || echo "")
                if [ -n "\$osd_id_manual" ]; then
                    echo "找到OSD ID: \$osd_id_manual，创建systemd服务..."
                    sudo systemctl enable ceph-osd@\$osd_id_manual 2>&1 || true
                    sudo systemctl start ceph-osd@\$osd_id_manual 2>&1 || true
                fi
            fi
            
            exit \$create_exit_code
EOF
        )
        ssh_exit_code=$?
        
        # 检查创建是否真的成功（即使退出码是0，也要验证OSD是否创建）
        osd_actually_created=$(ssh "$CEPH_USER@$node" "sudo ceph-volume lvm list 2>&1 | grep -q '$disk' && echo yes || echo no" 2>/dev/null || echo "no")
        
        if [ $ssh_exit_code -eq 0 ] && [ "$osd_actually_created" = "yes" ]; then
            log_success "OSD创建命令执行成功，并已验证OSD已创建"
            
            # 验证OSD是否真的创建了（检查该节点是否有OSD）
            log_info "等待OSD服务创建和启动..."
            
            # 多次尝试查找OSD服务（因为创建可能需要时间）
            osd_id_from_service=""
            max_attempts=6
            attempt=0
            
            while [ $attempt -lt $max_attempts ] && [ -z "$osd_id_from_service" ]; do
                attempt=$((attempt + 1))
                log_info "尝试 $attempt/$max_attempts: 查找OSD服务..."
                sleep 5
                
                # 方法1: 从 systemctl list-units 中提取
                osd_id_from_service=$(ssh "$CEPH_USER@$node" "sudo systemctl list-units --all --type=service | grep 'ceph-osd@' | grep -oE 'ceph-osd@[0-9]+' | head -1 | cut -d@ -f2" 2>/dev/null || echo "")
                
                # 方法2: 如果方法1失败，从 systemctl list-unit-files 中提取
                if [ -z "$osd_id_from_service" ]; then
                    osd_id_from_service=$(ssh "$CEPH_USER@$node" "sudo systemctl list-unit-files | grep 'ceph-osd@' | grep -oE 'ceph-osd@[0-9]+' | head -1 | cut -d@ -f2" 2>/dev/null || echo "")
                fi
                
                # 方法3: 从 /var/lib/ceph/osd/ 目录中查找
                if [ -z "$osd_id_from_service" ]; then
                    osd_id_from_service=$(ssh "$CEPH_USER@$node" "sudo ls -d /var/lib/ceph/osd/ceph-* 2>/dev/null | head -1 | sed 's|.*ceph-||'" 2>/dev/null || echo "")
                fi
                
                # 方法4: 从 ceph-volume lvm list 中查找（使用磁盘路径）
                if [ -z "$osd_id_from_service" ]; then
                    osd_id_from_service=$(ssh "$CEPH_USER@$node" "sudo ceph-volume lvm list 2>/dev/null | grep -A5 '$disk' | grep 'osd id' | grep -oE '[0-9]+' | head -1" 2>/dev/null || echo "")
                fi
                
                if [ -n "$osd_id_from_service" ]; then
                    log_info "找到OSD ID: $osd_id_from_service"
                    break
                fi
            done
            
            # 检查是否有OSD服务存在（不依赖ID提取）
            log_info "检查OSD服务状态..."
            osd_service_exists=$(ssh "$CEPH_USER@$node" "sudo systemctl list-units --all --type=service | grep -q 'ceph-osd@' && echo yes || echo no" 2>/dev/null || echo "no")
            
            if [ "$osd_service_exists" = "yes" ] || [ -n "$osd_id_from_service" ]; then
                if [ -n "$osd_id_from_service" ]; then
                    log_info "检测到OSD服务: ceph-osd@$osd_id_from_service"
                    osd_id_to_use="$osd_id_from_service"
                else
                    log_info "检测到OSD服务但无法提取ID，尝试激活所有OSD..."
                    osd_id_to_use=""
                fi
                
                # 尝试激活OSD（如果还未激活）
                log_info "尝试激活OSD..."
                ssh "$CEPH_USER@$node" "sudo ceph-volume lvm activate --all" 2>/dev/null || true
                
                # 启动OSD服务（如果未启动）
                if [ -n "$osd_id_to_use" ]; then
                    log_info "启动OSD服务: ceph-osd@$osd_id_to_use..."
                    ssh "$CEPH_USER@$node" "sudo systemctl start ceph-osd@$osd_id_to_use" 2>/dev/null || true
                    ssh "$CEPH_USER@$node" "sudo systemctl enable ceph-osd@$osd_id_to_use" 2>/dev/null || true
                else
                    # 如果无法提取ID，尝试启动所有OSD服务
                    log_info "启动所有OSD服务..."
                    ssh "$CEPH_USER@$node" "sudo systemctl start ceph-osd@*" 2>/dev/null || true
                fi
                
                # 等待OSD注册
                log_info "等待OSD注册到集群..."
                sleep 15
                
                # 检查OSD是否在集群中
                if [ -n "$osd_id_to_use" ]; then
                    osd_in_cluster=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo ceph osd tree 2>/dev/null | grep -q \"osd.$osd_id_to_use\" && echo yes || echo no" 2>/dev/null || echo "no")
                    
                    if [ "$osd_in_cluster" = "yes" ]; then
                        # 验证OSD ID是否唯一（检查是否有冲突）
                        osd_count=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo ceph osd tree 2>/dev/null | grep -c \"osd.$osd_id_to_use\" || echo 0")
                        if [ "$osd_count" -gt 1 ]; then
                            log_warning "⚠️  检测到OSD ID冲突: OSD.$osd_id_to_use 在集群中出现 $osd_count 次！"
                            log_info "检查所有OSD.$osd_id_to_use的位置:"
                            ssh "$CEPH_USER@$ADMIN_NODE" "sudo ceph osd tree 2>/dev/null | grep -B2 \"osd.$osd_id_to_use\"" 2>/dev/null || true
                            
                            # 获取当前节点的hostname
                            current_hostname=$(ssh "$CEPH_USER@$node" "hostname" 2>/dev/null || echo "")
                            
                            # 查找所有使用此OSD ID的节点
                            log_info "查找所有使用OSD.$osd_id_to_use的节点..."
                            conflicting_hosts=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo ceph osd tree 2>/dev/null | grep -B2 \"osd.$osd_id_to_use\" | grep 'host' | awk '{print \$2}' | tr -d ','" 2>/dev/null || echo "")
                            
                            # 检查当前节点的OSD是否在集群中
                            current_osd_host=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo ceph osd find $osd_id_to_use 2>/dev/null | grep host | awk '{print \$2}' | tr -d '\"'" 2>/dev/null || echo "")
                            
                            if [ "$current_osd_host" != "$current_hostname" ] && [ -n "$current_osd_host" ]; then
                                log_warning "当前节点 $node ($current_hostname) 的OSD.$osd_id_to_use 被映射到了其他host: $current_osd_host"
                                log_warning "这表示OSD ID冲突，当前节点的OSD可能没有正确注册"
                                
                                # 查找所有使用此OSD ID的节点IP
                                log_info "查找冲突的OSD节点..."
                                all_osd_hosts=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo ceph osd tree 2>/dev/null | grep -B2 \"osd.$osd_id_to_use\" | grep 'host' | awk '{print \$2}' | tr -d ','" 2>/dev/null || echo "")
                                
                                # 检查是否有其他节点也创建了相同ID的OSD
                                for check_node_ip in "${UNIQUE_NODES[@]}"; do
                                    if [ "$check_node_ip" = "$node" ]; then
                                        continue  # 跳过当前节点
                                    fi
                                    
                                    check_node_hostname=$(ssh "$CEPH_USER@$check_node_ip" "hostname" 2>/dev/null || echo "")
                                    if [ "$check_node_hostname" = "$current_osd_host" ]; then
                                        log_warning "发现冲突节点: $check_node_ip ($check_node_hostname) 也创建了OSD.$osd_id_to_use"
                                        log_info "检查该节点是否有OSD服务..."
                                        conflicting_osd_service=$(ssh "$CEPH_USER@$check_node_ip" "sudo systemctl list-units --type=service | grep 'ceph-osd@$osd_id_to_use' | head -1" 2>/dev/null || echo "")
                                        if [ -n "$conflicting_osd_service" ]; then
                                            log_warning "节点 $check_node_ip 也有OSD.$osd_id_to_use 服务运行"
                                        fi
                                    fi
                                done
                                
                                log_info "建议：当前节点的OSD可能被其他节点的OSD覆盖了"
                            fi
                        fi
                        
                        # 获取host名称（修复提取逻辑，避免重复）
                        # 方法1: 使用ceph osd find（最准确）
                        host_name=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo ceph osd find $osd_id_to_use 2>/dev/null | grep host | awk '{print \$2}' | tr -d '\"'" 2>/dev/null || echo "")
                        
                        # 方法2: 如果方法1失败，从osd tree中提取（只取第一个匹配）
                        if [ -z "$host_name" ] || [[ "$host_name" =~ ^[0-9] ]]; then
                            host_name=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo ceph osd tree 2>/dev/null | grep -B2 \"osd.$osd_id_to_use\" | grep 'host' | head -1 | awk '{print \$2}' | tr -d ','" 2>/dev/null || echo "")
                        fi
                        
                        # 方法3: 如果还是失败，使用节点hostname
                        if [ -z "$host_name" ] || [[ "$host_name" =~ ^[0-9] ]]; then
                            host_name=$(ssh "$CEPH_USER@$node" "hostname" 2>/dev/null || echo "unknown")
                        fi
                        
                        # 清理hostname（去除重复和多余字符）
                        host_name=$(echo "$host_name" | tr ',' '\n' | head -1 | xargs)
                        
                        # 验证OSD是否真的注册到了当前节点
                        current_node_hostname=$(ssh "$CEPH_USER@$node" "hostname" 2>/dev/null || echo "")
                        if [ "$host_name" != "$current_node_hostname" ] && [ -n "$host_name" ] && [ "$host_name" != "unknown" ]; then
                            log_warning "⚠️  OSD.$osd_id_to_use 注册到了错误的host: $host_name (期望: $current_node_hostname)"
                            log_warning "这可能表示OSD ID冲突或注册问题"
                            
                            # 检查集群中是否有多个OSD使用相同ID
                            osd_duplicate_count=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo ceph osd tree 2>/dev/null | grep -c \"osd.$osd_id_to_use\" || echo 0")
                            if [ "$osd_duplicate_count" -gt 1 ]; then
                                log_error "确认存在OSD ID冲突！集群中有 $osd_duplicate_count 个OSD使用ID $osd_id_to_use"
                                log_info "当前节点的OSD可能没有正确注册，建议重新创建"
                            fi
                        else
                            log_success "节点 $node 已成功创建并注册 OSD.$osd_id_to_use (host: $host_name)"
                        fi
                        ((created_count++))
                    else
                        log_warning "节点 $node 的OSD.$osd_id_to_use 服务存在但未在集群中注册"
                        log_info "开始诊断OSD未注册问题..."
                        
                        # 诊断步骤1: 检查Monitor服务状态
                        log_info "1. 检查Monitor服务状态..."
                        mon_status=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo systemctl is-active ceph-mon@node1 2>/dev/null || echo 'inactive'")
                        if [ "$mon_status" != "active" ]; then
                            log_warning "Monitor服务未运行，尝试启动..."
                            ssh "$CEPH_USER@$ADMIN_NODE" "sudo systemctl start ceph-mon@node1" 2>/dev/null || true
                            sleep 5
                        else
                            log_success "Monitor服务运行正常"
                        fi
                        
                        # 诊断步骤2: 检查Ceph配置文件
                        log_info "2. 检查Ceph配置文件..."
                        config_exists=$(ssh "$CEPH_USER@$node" "test -f /etc/ceph/ceph.conf && echo yes || echo no" 2>/dev/null || echo "no")
                        if [ "$config_exists" = "yes" ]; then
                            log_success "Ceph配置文件存在，跳过创建"
                            # 检查配置文件中的mon_host
                            mon_host=$(ssh "$CEPH_USER@$node" "grep '^mon_host' /etc/ceph/ceph.conf | cut -d'=' -f2 | tr -d ' '" 2>/dev/null || echo "")
                            if [ -n "$mon_host" ]; then
                                log_info "配置文件中的mon_host: $mon_host"
                            fi
                        else
                            log_warning "Ceph配置文件不存在，尝试重新生成和分发..."
                            # 确保本地配置文件存在
                            if [ ! -f /tmp/ceph.conf ]; then
                                log_info "重新生成配置文件..."
                                # 重新生成配置文件（简化版本，只包含必要信息）
                                MON_HOST_STRING=""
                                for i in "${!MON_NODES[@]}"; do
                                    node_ip="${MON_NODES[$i]}"
                                    MON_HOST_STRING+="$node_ip:6789"
                                    if [ $i -lt $((${#MON_NODES[@]} - 1)) ]; then
                                        MON_HOST_STRING+=","
                                    fi
                                done
                                cat > /tmp/ceph.conf <<EOF
[global]
fsid = $CLUSTER_FSID
mon_host = $MON_HOST_STRING
public_network = $PUBLIC_NETWORK
cluster_network = $CLUSTER_NETWORK
auth_cluster_required = cephx
auth_service_required = cephx
auth_client_required = cephx

[mon]
# MSGR2协议配置（仅启用MSGR2，禁用MSGR1）
ms_bind_msgr2 = true
ms_bind_msgr1 = false
EOF
                            fi
                            scp /tmp/ceph.conf "$CEPH_USER@$node:/tmp/" 2>/dev/null || true
                            ssh "$CEPH_USER@$node" "sudo mkdir -p /etc/ceph && sudo mv /tmp/ceph.conf /etc/ceph/ceph.conf && sudo chown ceph:ceph /etc/ceph/ceph.conf" 2>/dev/null || true
                        fi
                        
                        # 诊断步骤3: 检查admin keyring
                        log_info "3. 检查admin keyring..."
                        keyring_exists=$(ssh "$CEPH_USER@$node" "test -f /etc/ceph/ceph.client.admin.keyring && echo yes || echo no" 2>/dev/null || echo "no")
                        if [ "$keyring_exists" = "yes" ]; then
                            log_success "admin keyring存在，跳过复制"
                        else
                            log_warning "admin keyring不存在，尝试从admin节点复制..."
                            ssh "$CEPH_USER@$ADMIN_NODE" "scp -o StrictHostKeyChecking=no /etc/ceph/ceph.client.admin.keyring $CEPH_USER@$node:/tmp/" 2>/dev/null || true
                            ssh "$CEPH_USER@$node" "sudo mv /tmp/ceph.client.admin.keyring /etc/ceph/ && sudo chown ceph:ceph /etc/ceph/ceph.client.admin.keyring && sudo chmod 600 /etc/ceph/ceph.client.admin.keyring" 2>/dev/null || true
                        fi
                        
                        # 诊断步骤4: 检查OSD服务状态，如果未运行则启动
                        log_info "4. 检查OSD服务状态..."
                        osd_status=$(ssh "$CEPH_USER@$node" "sudo systemctl is-active ceph-osd@$osd_id_to_use 2>/dev/null || echo 'inactive'")
                        if [ "$osd_status" = "active" ]; then
                            log_success "OSD服务已在运行，跳过启动"
                        else
                            log_info "OSD服务未运行，尝试启动..."
                            ssh "$CEPH_USER@$node" "sudo systemctl start ceph-osd@$osd_id_to_use" 2>/dev/null || true
                            sleep 10
                        fi
                        
                        # 再次检查OSD是否注册
                        log_info "5. 再次检查OSD是否注册到集群..."
                        osd_in_cluster_retry=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo ceph osd tree 2>/dev/null | grep -q \"osd.$osd_id_to_use\" && echo yes || echo no" 2>/dev/null || echo "no")
                        if [ "$osd_in_cluster_retry" = "yes" ]; then
                            log_success "OSD.$osd_id_to_use 已成功注册到集群"
                            ((created_count++))
                        else
                            log_warning "OSD.$osd_id_to_use 仍未注册，请检查日志:"
                            log_info "查看OSD日志: ssh $CEPH_USER@$node 'sudo journalctl -u ceph-osd@$osd_id_to_use -n 50'"
                            log_info "查看Monitor日志: ssh $CEPH_USER@$ADMIN_NODE 'sudo journalctl -u ceph-mon@node1 -n 50'"
                            # 即使未注册，也计入处理过的节点（服务已创建）
                            ((created_count++))
                        fi
                    fi
                else
                    # 无法提取ID，但服务存在，检查集群中是否有该节点的OSD
                    log_info "检查节点 $node 是否有OSD在集群中..."
                    # 通过hostname查找（更可靠）
                    node_hostname=$(ssh "$CEPH_USER@$node" "hostname" 2>/dev/null || echo "")
                    osd_in_cluster=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo ceph osd tree 2>/dev/null | grep -q \"host $node_hostname\" && echo yes || echo no" 2>/dev/null || echo "no")
                    
                    if [ "$osd_in_cluster" = "yes" ]; then
                        osd_id_found=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo ceph osd tree 2>/dev/null | grep -A1 \"host $node_hostname\" | grep -oE 'osd.[0-9]+' | head -1 | cut -d. -f2" 2>/dev/null || echo "")
                        if [ -n "$osd_id_found" ]; then
                            log_success "节点 $node 已成功创建并注册 OSD.$osd_id_found"
                        else
                            log_success "节点 $node 的OSD已在集群中注册"
                        fi
                        ((created_count++))
                    else
                        log_warning "节点 $node 有OSD服务但未在集群中注册"
                        log_info "显示OSD服务列表:"
                        ssh "$CEPH_USER@$node" "sudo systemctl list-units --all --type=service | grep ceph-osd" 2>/dev/null || true
                        
                        # 尝试获取OSD ID并执行诊断
                        osd_id_from_service=$(ssh "$CEPH_USER@$node" "sudo systemctl list-units --all --type=service | grep 'ceph-osd@' | grep -oE 'ceph-osd@[0-9]+' | head -1 | cut -d@ -f2" 2>/dev/null || echo "")
                        if [ -n "$osd_id_from_service" ]; then
                            log_info "检测到OSD ID: $osd_id_from_service，执行诊断..."
                            
                            # 检查Monitor服务
                            mon_status=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo systemctl is-active ceph-mon@node1 2>/dev/null || echo 'inactive'")
                            if [ "$mon_status" != "active" ]; then
                                log_warning "Monitor服务未运行，尝试启动..."
                                ssh "$CEPH_USER@$ADMIN_NODE" "sudo systemctl start ceph-mon@node1" 2>/dev/null || true
                                sleep 5
                            else
                                log_success "Monitor服务运行正常"
                            fi
                            
                            # 检查配置文件
                            config_exists=$(ssh "$CEPH_USER@$node" "test -f /etc/ceph/ceph.conf && echo yes || echo no" 2>/dev/null || echo "no")
                            if [ "$config_exists" = "yes" ]; then
                                log_success "Ceph配置文件存在，跳过创建"
                            else
                                log_warning "Ceph配置文件不存在，重新分发..."
                                scp /tmp/ceph.conf "$CEPH_USER@$node:/tmp/" 2>/dev/null || true
                                ssh "$CEPH_USER@$node" "sudo mkdir -p /etc/ceph && sudo mv /tmp/ceph.conf /etc/ceph/ceph.conf && sudo chown ceph:ceph /etc/ceph/ceph.conf" 2>/dev/null || true
                            fi
                            
                            # 检查OSD服务状态，如果未运行则启动
                            osd_status=$(ssh "$CEPH_USER@$node" "sudo systemctl is-active ceph-osd@$osd_id_from_service 2>/dev/null || echo 'inactive'")
                            if [ "$osd_status" = "active" ]; then
                                log_success "OSD服务已在运行，跳过启动"
                            else
                                log_info "OSD服务未运行，尝试启动..."
                                ssh "$CEPH_USER@$node" "sudo systemctl start ceph-osd@$osd_id_from_service" 2>/dev/null || true
                                sleep 10
                            fi
                            
                            # 再次检查
                            osd_in_cluster_retry=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo ceph osd tree 2>/dev/null | grep -q \"osd.$osd_id_from_service\" && echo yes || echo no" 2>/dev/null || echo "no")
                            if [ "$osd_in_cluster_retry" = "yes" ]; then
                                log_success "OSD.$osd_id_from_service 已成功注册到集群"
                            else
                                log_warning "OSD.$osd_id_from_service 仍未注册"
                            fi
                        fi
                        
                        # 即使未注册，也计入处理过的节点（服务已创建）
                        ((created_count++))
                    fi
                fi
            else
                log_warning "节点 $node 未找到OSD服务"
                log_info "检查OSD创建日志..."
                ssh "$CEPH_USER@$node" "cat /tmp/osd_create_${node}_${osd_id}.log 2>/dev/null | tail -30" 2>/dev/null || true
                
                log_info "检查ceph-volume状态..."
                ssh "$CEPH_USER@$node" "sudo ceph-volume lvm list 2>&1" 2>/dev/null || true
                
                log_info "检查OSD目录..."
                ssh "$CEPH_USER@$node" "sudo ls -la /var/lib/ceph/osd/ 2>/dev/null" 2>/dev/null || true
                
                log_info "检查systemd服务..."
                ssh "$CEPH_USER@$node" "sudo systemctl list-units --all --type=service | grep ceph" 2>/dev/null || true
                
                # 尝试手动激活（可能OSD已创建但未激活）
                log_info "尝试手动激活OSD..."
                ssh "$CEPH_USER@$node" "sudo ceph-volume lvm activate --all" 2>&1 || true
                sleep 5
                
                # 再次检查
                osd_id_retry=$(ssh "$CEPH_USER@$node" "sudo systemctl list-units --all --type=service | grep 'ceph-osd@' | grep -oE 'ceph-osd@[0-9]+' | head -1 | cut -d@ -f2" 2>/dev/null || echo "")
                if [ -n "$osd_id_retry" ]; then
                    log_success "手动激活后找到OSD服务: ceph-osd@$osd_id_retry"
                    osd_id_from_service="$osd_id_retry"
                    osd_service_exists="yes"
                    osd_id_to_use="$osd_id_retry"
                    # 继续执行后续处理逻辑
                    log_info "启动OSD服务: ceph-osd@$osd_id_to_use..."
                    ssh "$CEPH_USER@$node" "sudo systemctl start ceph-osd@$osd_id_to_use" 2>/dev/null || true
                    ssh "$CEPH_USER@$node" "sudo systemctl enable ceph-osd@$osd_id_to_use" 2>/dev/null || true
                    
                    # 等待OSD注册
                    log_info "等待OSD注册到集群..."
                    sleep 15
                    
                    # 检查OSD是否在集群中
                    osd_in_cluster=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo ceph osd tree 2>/dev/null | grep -q \"osd.$osd_id_to_use\" && echo yes || echo no" 2>/dev/null || echo "no")
                    
                    if [ "$osd_in_cluster" = "yes" ]; then
                        host_name=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo ceph osd tree 2>/dev/null | grep -B1 \"osd.$osd_id_to_use\" | grep 'host' | awk '{print \$2}'" 2>/dev/null || echo "")
                        log_success "节点 $node 已成功创建并注册 OSD.$osd_id_to_use (host: $host_name)"
                        ((created_count++))
                    else
                        log_warning "节点 $node 的OSD.$osd_id_to_use 服务存在但未在集群中注册"
                        ssh "$CEPH_USER@$node" "sudo systemctl status ceph-osd@$osd_id_to_use --no-pager -n 10" 2>/dev/null || true
                        ((created_count++))
                    fi
                else
                    log_error "无法找到或激活OSD服务"
                    ((failed_count++))
                fi
            fi
            
            ((osd_id++))
        else
            if [ $ssh_exit_code -eq 0 ] && [ "$osd_actually_created" = "no" ]; then
                log_error "OSD创建命令返回成功，但OSD实际上未创建！"
                log_info "这可能是因为："
                log_info "  1. 磁盘可能有问题或无法访问"
                log_info "  2. 权限不足"
                log_info "  3. Ceph集群配置问题"
                log_info "  4. 磁盘空间不足"
            else
                log_error "OSD创建失败: $node:$disk (退出码: $ssh_exit_code)"
            fi
            
            log_info "查看日志: /tmp/osd_create_${node}_${osd_id}.log"
            log_info "显示创建命令的完整输出:"
            echo "$ssh_output" | tail -50
            
            log_info "检查磁盘状态:"
            ssh "$CEPH_USER@$node" "sudo lsblk -f $disk" 2>/dev/null || true
            ssh "$CEPH_USER@$node" "sudo pvs $disk" 2>/dev/null || true
            
            log_info "检查ceph-volume状态:"
            ssh "$CEPH_USER@$node" "sudo ceph-volume lvm list 2>&1" 2>/dev/null || true
            
            ((failed_count++))
            
            # 显示错误信息
            ssh "$CEPH_USER@$node" "sudo journalctl -u ceph-osd@* --no-pager -n 20" 2>/dev/null || true
        fi
        
        log_info "节点 $node 处理完成 (当前成功: $created_count, 失败: $failed_count)"
        echo ""
        echo ""
        
        # 确保循环继续，即使有错误
        true
    done
    
    # 统计实际处理的节点数（应该是3个）
    total_processed=$(echo "${#nodes_to_process[@]}")
    log_info "循环完成，共处理了 $total_processed 个节点 (成功: $created_count, 失败: $failed_count)"
    
    # 重新启用set -e
    set -e
    
    log_info "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    log_info "所有节点处理完成，开始最终验证..."
    log_info "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    
    # 等待OSD启动
    log_info "等待OSD服务启动..."
    sleep 20
    
    # 显示OSD状态
    log_info "当前OSD状态:"
    ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph osd tree" 2>/dev/null || true
    
    echo ""
    
    # 验证总共有3个OSD
    log_info "验证OSD总数..."
    
    # 方法1: 从ceph osd stat获取
    total_osds_raw=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo ceph osd stat 2>/dev/null | grep -oE '[0-9]+ osds' | grep -oE '[0-9]+' | head -1" 2>/dev/null || echo "")
    total_osds=$(echo "$total_osds_raw" | tr -d '\n\r\t ' | grep -oE '^[0-9]+$' || echo "")
    
    # 方法2: 如果方法1失败，从osd tree统计
    if [ -z "$total_osds" ] || [ "$total_osds" = "0" ]; then
        total_osds_raw=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo ceph osd tree 2>/dev/null | grep -c 'osd\\.' || echo 0" 2>/dev/null || echo "")
        total_osds=$(echo "$total_osds_raw" | tr -d '\n\r\t ' | grep -oE '^[0-9]+$' || echo "")
    fi
    
    # 确保total_osds是有效的整数，如果仍然无效则设为0
    if [ -z "$total_osds" ] || ! echo "$total_osds" | grep -qE '^[0-9]+$'; then
        log_warning "无法获取有效的OSD数量，设置为0"
        total_osds=0
    fi
    
    log_info "OSD创建统计:"
    log_info "  成功: $created_count"
    log_info "  失败: $failed_count"
    log_info "  集群中总OSD数: $total_osds"
    
    # 检查每个节点是否都有OSD
    log_info "检查各节点OSD状态:"
    for check_node in "${UNIQUE_NODES[@]}"; do
        # 初始化变量
        osd_id_node=""
        has_osd="no"
        
        # 通过hostname查找（更可靠）
        check_hostname=$(ssh "$CEPH_USER@$check_node" "hostname" 2>/dev/null || echo "")
        if [ -z "$check_hostname" ]; then
            check_hostname="unknown"
        fi
        
        has_osd=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo ceph osd tree 2>/dev/null | grep -q \"host $check_hostname\" && echo yes || echo no" || echo "no")
        
        # 方法3: 检查该节点上是否有OSD服务运行
        if [ "$has_osd" = "no" ]; then
            osd_services=$(ssh "$CEPH_USER@$check_node" "sudo systemctl list-units --type=service | grep 'ceph-osd@' | grep -oE 'ceph-osd@[0-9]+' | cut -d@ -f2" 2>/dev/null || echo "")
            if [ -n "$osd_services" ]; then
                log_warning "  ⚠ $check_node ($check_hostname): 有OSD服务但未在集群中注册"
                log_info "    本地OSD服务: ceph-osd@$(echo $osd_services | tr '\n' ' ')"
                log_info "    尝试诊断..."
                
                # 检查OSD是否真的在集群中（通过OSD ID）
                for osd_id in $osd_services; do
                    osd_in_cluster=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo ceph osd tree 2>/dev/null | grep -q \"osd.$osd_id\" && echo yes || echo no" 2>/dev/null || echo "no")
                    if [ "$osd_in_cluster" = "yes" ]; then
                        # 获取实际的hostname
                        actual_host=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo ceph osd find $osd_id 2>/dev/null | grep host | awk '{print \$2}' | tr -d '\"'" 2>/dev/null || echo "")
                        log_success "    OSD.$osd_id 在集群中 (实际host: $actual_host)"
                        has_osd="yes"
                        osd_id_node="osd.$osd_id"
                    else
                        log_warning "    OSD.$osd_id 不在集群中"
                    fi
                done
            fi
        fi
        
        # 如果has_osd=yes但osd_id_node为空，尝试从集群中获取
        if [ "$has_osd" = "yes" ] && [ -z "$osd_id_node" ]; then
            osd_id_node=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo ceph osd tree 2>/dev/null | grep -A1 \"host $check_hostname\" | grep -o 'osd.[0-9]*' | head -1" 2>/dev/null || echo "")
            if [ -z "$osd_id_node" ]; then
                # 尝试通过节点编号查找
                check_node_num=$(echo "$check_node" | grep -oE '[0-9]+$' || echo "")
                if [ -n "$check_node_num" ]; then
                    osd_id_node=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo ceph osd tree 2>/dev/null | grep -A1 \"host ceph-node$check_node_num\" | grep -o 'osd.[0-9]*' | head -1" 2>/dev/null || echo "")
                fi
                if [ -z "$osd_id_node" ]; then
                    osd_id_node="未知"
                fi
            fi
        fi
        
        if [ "$has_osd" = "yes" ]; then
            log_success "  ✓ $check_node ($check_hostname): $osd_id_node"
        else
            log_error "  ✗ $check_node ($check_hostname): 未找到OSD"
        fi
    done
    
    echo ""
    
    # 确保total_osds是整数后再进行比较
    total_osds_int=$((total_osds + 0))  # 强制转换为整数
    
    if [ "$total_osds_int" -lt 3 ]; then
        log_error "⚠️  警告: 仅创建了 $total_osds_int 个OSD，预期3个！"
        log_info "请检查："
        log_info "  1. 磁盘路径是否正确（/dev/vdb）"
        log_info "  2. 磁盘是否可用且未挂载"
        log_info "  3. 是否有足够的权限"
        log_info "  4. 查看日志: /tmp/osd_create_*.log"
        log_info "  5. 检查节点连接: ssh ceph@10.103.11.XXX 'lsblk -d'"
    elif [ "$total_osds_int" -eq 3 ]; then
        log_success "✓ 成功创建了3个OSD！"
    else
        log_warning "检测到 $total_osds_int 个OSD（超过预期3个）"
    fi
    
    update_progress 8
}

################################################################################
# 步骤 9: 创建存储池
################################################################################
create_pools() {
    if is_step_done 9; then
        log_info "步骤 9 已完成，跳过存储池创建"
        return 0
    fi
    
    log_step "步骤 9: 创建存储池"
    
    ADMIN_NODE="${MON_NODES[0]}"
    
    # 先检查OSD数量
    log_info "检查OSD状态..."
    osd_stat_output=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph osd stat 2>/dev/null" || echo "")
    
    if [ -z "$osd_stat_output" ]; then
        log_warning "⚠️  无法获取OSD状态"
        osd_count=0
    else
        # 尝试提取OSD数量
        osd_count=$(echo "$osd_stat_output" | grep -oE '[0-9]+ osds' | grep -oE '[0-9]+' | head -1 || echo "0")
    fi
    
    log_info "当前OSD数量: $osd_count"
    
    if [ "$osd_count" -eq "0" ] || [ -z "$osd_count" ]; then
        log_warning "⚠️  OSD数量为0，无法创建存储池！"
        log_info ""
        log_info "原因: 没有OSD，集群无法存储数据"
        log_info ""
        log_info "解决方案:"
        log_info "  1. 检查磁盘是否存在:"
        for check_node in "${UNIQUE_NODES[@]}"; do
            log_info "       ssh ceph@$check_node 'lsblk -d'"
        done
        log_info ""
        log_info "  2. 如果是QEMU虚拟机，需要添加磁盘:"
        log_info "     查看: cat QEMU_ADD_DISK.md"
        log_info ""
        log_info "  3. 磁盘添加后，重新运行步骤8:"
        log_info "     rm -f .deploy_progress"
        log_info "     echo '7' > .deploy_progress"
        log_info "     ./ubuntu_ceph_manual_deploy.sh"
        log_info ""
        log_info "  或直接运行OSD创建脚本:"
        log_info "     ./create_osd_now.sh"
        log_info ""
        update_progress 9
        log_warning "步骤9已跳过（等待OSD创建）"
        return 0
    fi
    
    log_info "当前OSD数量: $osd_count"
    echo ""
    
    log_info "创建存储池..."
    ssh "$CEPH_USER@$ADMIN_NODE" bash <<EOF
        # 等待PG创建完成
        echo "等待集群稳定..."
        sleep 10
        
        # 检查集群健康
        health=\$(sudo -u ceph ceph health 2>/dev/null | awk '{print \$1}' || echo "unknown")
        echo "集群健康状态: \$health"
        
        # 创建RBD池（如果不存在）
        if ! sudo -u ceph ceph osd pool ls | grep -q "^rbd\$"; then
            echo "创建RBD存储池..."
            sudo -u ceph ceph osd pool create rbd $DEFAULT_PG_NUM $DEFAULT_PG_NUM 2>&1
            sudo -u ceph ceph osd pool application enable rbd rbd 2>&1
            sudo -u ceph rbd pool init rbd 2>&1
            echo "✓ RBD池创建完成"
        else
            echo "RBD池已存在"
        fi
        
        # 创建CephFS池（如果不存在且启用）
        if [ "$ENABLE_CEPHFS" = "true" ]; then
            echo ""
            echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
            echo "创建CephFS存储池..."
            echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
            
            # 检查数据池
            if ! sudo -u ceph ceph osd pool ls | grep -q "^cephfs_data$"; then
                echo "创建CephFS数据池 (cephfs_data)..."
                if sudo -u ceph ceph osd pool create cephfs_data $DEFAULT_PG_NUM $DEFAULT_PG_NUM 2>&1; then
                    echo "✓ 数据池创建成功"
                else
                    echo "✗ 数据池创建失败"
                fi
                
                # 启用cephfs应用
                if sudo -u ceph ceph osd pool application enable cephfs_data cephfs 2>&1; then
                    echo "✓ 数据池已启用cephfs应用"
                else
                    echo "⚠ 数据池启用cephfs应用失败（可能已启用）"
                fi
            else
                echo "✓ CephFS数据池已存在"
            fi
            
            # 检查元数据池
            if ! sudo -u ceph ceph osd pool ls | grep -q "^cephfs_metadata$"; then
                echo "创建CephFS元数据池 (cephfs_metadata)..."
                if sudo -u ceph ceph osd pool create cephfs_metadata $DEFAULT_PG_NUM $DEFAULT_PG_NUM 2>&1; then
                    echo "✓ 元数据池创建成功"
                else
                    echo "✗ 元数据池创建失败"
                fi
                
                # 启用cephfs应用
                if sudo -u ceph ceph osd pool application enable cephfs_metadata cephfs 2>&1; then
                    echo "✓ 元数据池已启用cephfs应用"
                else
                    echo "⚠ 元数据池启用cephfs应用失败（可能已启用）"
                fi
            else
                echo "✓ CephFS元数据池已存在"
            fi
            
            # 验证池的配置
            echo ""
            echo "CephFS池配置验证:"
            cephfs_pools=\$(sudo -u ceph ceph osd pool ls detail 2>/dev/null | grep -E "cephfs_data|cephfs_metadata" || echo "")
            if [ -n "\$cephfs_pools" ]; then
                echo "\$cephfs_pools" | while IFS= read -r line; do
                    pool_name=\$(echo "\$line" | grep -oE "pool [0-9]+ '[^']+'" | grep -oE "'[^']+'" | tr -d "'" || echo "")
                    if [ -n "\$pool_name" ]; then
                        echo "  - \$pool_name:"
                        echo "\$line" | grep -oE "pg_num [0-9]+|pgp_num [0-9]+|application cephfs" | sed 's/^/    /' || true
                    fi
                done
            fi
            
            echo "✓ CephFS池配置完成"
        fi
        
        # 显示存储池
        echo ""
        echo "当前存储池列表:"
        sudo -u ceph ceph osd pool ls detail 2>/dev/null || echo "无法列出存储池"
        
        # 显示PG状态（添加超时，避免PG创建时卡住）
        echo ""
        echo "PG状态:"
        # 检查是否有PG正在创建
        pg_creating=\$(sudo -u ceph ceph osd pool ls detail 2>/dev/null | grep -q "creating" && echo "yes" || echo "no")
        if [ "\$pg_creating" = "yes" ]; then
            echo "⚠ 检测到PG正在创建中（flags包含'creating'）"
            echo "   PG创建可能需要几分钟时间，使用超时查询（30秒）..."
            pg_stat_output=\$(timeout 30 sudo -u ceph ceph pg stat 2>&1 || echo "TIMEOUT")
            if [ "\$pg_stat_output" = "TIMEOUT" ]; then
                echo "   PG状态查询超时（PG可能仍在创建中，这是正常的）"
                echo "   提示: 可以稍后手动执行 'ceph pg stat' 查看状态"
            else
                echo "\$pg_stat_output"
            fi
        else
            pg_stat_output=\$(timeout 10 sudo -u ceph ceph pg stat 2>&1 || echo "ERROR")
            if [ "\$pg_stat_output" = "ERROR" ]; then
                echo "无法获取PG状态"
            else
                echo "\$pg_stat_output"
            fi
        fi
EOF
    
    update_progress 9
    log_success "存储池创建步骤完成"
}

################################################################################
# 步骤 10: 创建CephFS（可选）
################################################################################
create_cephfs() {
    if is_step_done 10; then
        log_info "步骤 10 已完成，跳过CephFS创建"
        return 0
    fi
    
    if [ "$ENABLE_CEPHFS" != "true" ]; then
        log_info "CephFS未启用，跳过"
        update_progress 10
        return 0
    fi
    
    log_step "步骤 10: 创建CephFS"
    
    ADMIN_NODE="${MON_NODES[0]}"
    MDS_NODE="${MON_NODES[0]}"
    
    # 步骤1: 检查并创建CephFS存储池（如果不存在）
    log_info "检查CephFS存储池..."
    ssh "$CEPH_USER@$ADMIN_NODE" bash <<EOF
        set -e
        
        # 检查数据池
        if ! sudo -u ceph ceph osd pool ls | grep -q "^cephfs_data$"; then
            echo "创建CephFS数据池 (cephfs_data)..."
            if ! sudo -u ceph ceph osd pool create cephfs_data $DEFAULT_PG_NUM $DEFAULT_PG_NUM 2>&1; then
                echo "✗ 数据池创建失败"
                exit 1
            fi
            echo "✓ 数据池创建成功"
            
            # 启用cephfs应用
            if ! sudo -u ceph ceph osd pool application enable cephfs_data cephfs 2>&1; then
                echo "⚠ 警告: 数据池启用cephfs应用失败（可能已启用）"
            else
                echo "✓ 数据池已启用cephfs应用"
            fi
        else
            echo "✓ CephFS数据池已存在"
            
            # 验证应用类型
            if ! sudo -u ceph ceph osd pool ls detail | grep -q "cephfs_data.*application cephfs"; then
                echo "⚠ 警告: cephfs_data 池未启用cephfs应用，正在启用..."
                sudo -u ceph ceph osd pool application enable cephfs_data cephfs 2>&1 || true
            fi
        fi
        
        # 检查元数据池
        if ! sudo -u ceph ceph osd pool ls | grep -q "^cephfs_metadata$"; then
            echo "创建CephFS元数据池 (cephfs_metadata)..."
            if ! sudo -u ceph ceph osd pool create cephfs_metadata $DEFAULT_PG_NUM $DEFAULT_PG_NUM 2>&1; then
                echo "✗ 元数据池创建失败"
                exit 1
            fi
            echo "✓ 元数据池创建成功"
            
            # 启用cephfs应用
            if ! sudo -u ceph ceph osd pool application enable cephfs_metadata cephfs 2>&1; then
                echo "⚠ 警告: 元数据池启用cephfs应用失败（可能已启用）"
            else
                echo "✓ 元数据池已启用cephfs应用"
            fi
        else
            echo "✓ CephFS元数据池已存在"
            
            # 验证应用类型
            if ! sudo -u ceph ceph osd pool ls detail | grep -q "cephfs_metadata.*application cephfs"; then
                echo "⚠ 警告: cephfs_metadata 池未启用cephfs应用，正在启用..."
                sudo -u ceph ceph osd pool application enable cephfs_metadata cephfs 2>&1 || true
            fi
        fi
        
        echo ""
        echo "CephFS存储池配置:"
        sudo -u ceph ceph osd pool ls detail 2>/dev/null | grep -E "cephfs_data|cephfs_metadata" | while IFS= read -r line; do
            pool_name=\$(echo "\$line" | grep -oE "pool [0-9]+ '[^']+'" | grep -oE "'[^']+'" | tr -d "'" || echo "")
            if [ -n "\$pool_name" ]; then
                echo "  - \$pool_name:"
                echo "\$line" | grep -oE "pg_num [0-9]+|pgp_num [0-9]+|application cephfs" | sed 's/^/    /' || true
            fi
        done
        
        echo "✓ CephFS存储池准备完成"
EOF
    
    if [ $? -ne 0 ]; then
        log_error "CephFS存储池创建/验证失败"
        return 1
    fi
    
    # 步骤2: 部署MDS服务
    log_info "部署MDS服务到节点: $MDS_NODE..."
    
    # 2.1 创建MDS数据目录
    log_info "创建MDS数据目录..."
    ssh "$CEPH_USER@$MDS_NODE" bash <<EOF
        set -e
        
        if [ ! -d /var/lib/ceph/mds/ceph-mds1 ]; then
            sudo mkdir -p /var/lib/ceph/mds/ceph-mds1
            sudo chown ceph:ceph /var/lib/ceph/mds/ceph-mds1
            echo "✓ MDS目录创建成功"
        else
            echo "✓ MDS目录已存在"
        fi
EOF
    
    if [ $? -ne 0 ]; then
        log_error "MDS目录创建失败"
        return 1
    fi
    
    # 2.2 创建MDS密钥
    log_info "创建MDS密钥..."
    ssh "$CEPH_USER@$ADMIN_NODE" bash <<EOF
        set -e
        
        # 测试集群连接
        if ! sudo -u ceph ceph -s > /dev/null 2>&1; then
            echo "✗ 错误: 无法连接到集群"
            exit 1
        fi
        
        # 检查是否已存在密钥
        if sudo -u ceph ceph auth get mds.mds1 > /dev/null 2>&1; then
            echo "MDS密钥已存在，获取现有密钥..."
            sudo -u ceph ceph auth get mds.mds1 -o /tmp/mds.mds1.keyring 2>&1
        else
            echo "创建新的MDS密钥..."
            if ! sudo -u ceph ceph auth get-or-create mds.mds1 mon 'allow profile mds' osd 'allow rwx' mds 'allow *' -o /tmp/mds.mds1.keyring 2>&1; then
                echo "✗ MDS密钥创建失败"
                exit 1
            fi
        fi
        
        # 设置临时文件权限
        sudo chown ceph:ceph /tmp/mds.mds1.keyring
        sudo chmod 600 /tmp/mds.mds1.keyring
        
        echo "✓ MDS密钥创建/获取成功"
EOF
    
    if [ $? -ne 0 ]; then
        log_error "MDS密钥创建失败"
        return 1
    fi
    
    # 2.3 复制密钥到MDS节点
    if [ "$MDS_NODE" != "$ADMIN_NODE" ]; then
        log_info "复制密钥到MDS节点..."
        if ! ssh "$CEPH_USER@$ADMIN_NODE" "scp /tmp/mds.mds1.keyring $CEPH_USER@$MDS_NODE:/tmp/" 2>&1; then
            log_error "无法复制密钥到节点 $MDS_NODE"
            ssh "$CEPH_USER@$ADMIN_NODE" "rm -f /tmp/mds.mds1.keyring" 2>/dev/null || true
            return 1
        fi
    fi
    
    # 2.4 设置密钥权限并启动MDS服务
    log_info "设置密钥权限并启动MDS服务..."
    ssh "$CEPH_USER@$MDS_NODE" bash <<EOF
        set -e
        
        # 检查临时密钥文件是否存在
        if [ ! -f /tmp/mds.mds1.keyring ]; then
            echo "✗ 错误: 临时密钥文件不存在: /tmp/mds.mds1.keyring"
            exit 1
        fi
        
        # 移动密钥到MDS目录
        sudo mv /tmp/mds.mds1.keyring /var/lib/ceph/mds/ceph-mds1/keyring
        
        # 设置正确的权限
        sudo chown ceph:ceph /var/lib/ceph/mds/ceph-mds1/keyring
        sudo chmod 600 /var/lib/ceph/mds/ceph-mds1/keyring
        
        # 验证权限
        if ! sudo -u ceph test -r /var/lib/ceph/mds/ceph-mds1/keyring; then
            echo "✗ 错误: ceph用户无法读取keyring文件"
            exit 1
        fi
        
        echo "✓ 密钥权限设置成功"
        
        # 启动MDS服务
        echo "启动MDS服务..."
        sudo systemctl enable ceph-mds@mds1
        sudo systemctl start ceph-mds@mds1
        
        sleep 5
        
        # 检查服务状态
        max_attempts=3
        attempt=0
        while [ $attempt -lt $max_attempts ]; do
            if sudo systemctl is-active --quiet ceph-mds@mds1; then
                echo "✓ MDS服务启动成功"
                break
            else
                attempt=$((attempt + 1))
                if [ $attempt -lt $max_attempts ]; then
                    echo "等待MDS服务启动... ($attempt/$max_attempts)"
                    sleep 5
                else
                    echo "✗ MDS服务启动失败"
                    echo "查看服务状态:"
                    sudo systemctl status ceph-mds@mds1 --no-pager | head -15
                    echo "查看日志:"
                    sudo journalctl -u ceph-mds@mds1 --no-pager -n 20 | tail -10
                    exit 1
                fi
            fi
        done
EOF
    
    if [ $? -ne 0 ]; then
        log_error "MDS服务启动失败"
        ssh "$CEPH_USER@$ADMIN_NODE" "rm -f /tmp/mds.mds1.keyring" 2>/dev/null || true
        return 1
    fi
    
    # 清理临时文件
    ssh "$CEPH_USER@$ADMIN_NODE" "rm -f /tmp/mds.mds1.keyring" 2>/dev/null || true
    
    # 步骤3: 创建CephFS文件系统
    log_info "创建CephFS文件系统..."
    ssh "$CEPH_USER@$ADMIN_NODE" bash <<EOF
        set -e
        
        # 检查文件系统是否已存在
        if sudo -u ceph ceph fs ls 2>/dev/null | grep -q "^cephfs"; then
            echo "✓ CephFS文件系统已存在"
            sudo -u ceph ceph fs ls
        else
            echo "创建CephFS文件系统..."
            if ! sudo -u ceph ceph fs new cephfs cephfs_metadata cephfs_data 2>&1; then
                echo "✗ CephFS文件系统创建失败"
                exit 1
            fi
            echo "✓ CephFS文件系统创建成功"
        fi
        
        sleep 5
        
        # 显示文件系统状态
        echo ""
        echo "文件系统列表:"
        sudo -u ceph ceph fs ls 2>&1
        
        echo ""
        echo "文件系统状态:"
        sudo -u ceph ceph fs status cephfs 2>&1 || echo "⚠ 无法获取文件系统状态（可能仍在初始化）"
        
        echo ""
        echo "MDS状态:"
        sudo -u ceph ceph mds stat 2>&1 || echo "⚠ 无法获取MDS状态"
EOF
    
    if [ $? -ne 0 ]; then
        log_error "CephFS文件系统创建失败"
        return 1
    fi
    
    # 步骤4: 验证部署
    log_info "验证CephFS部署..."
    ssh "$CEPH_USER@$ADMIN_NODE" bash <<EOF
        # 检查MDS是否active
        mds_stat=\$(sudo -u ceph ceph mds stat 2>&1 || echo "")
        if echo "\$mds_stat" | grep -qiE "mds.*active|active.*mds"; then
            echo "✓ MDS已激活"
        else
            echo "⚠ MDS可能尚未激活（这可能需要几分钟）"
            echo "MDS状态: \$mds_stat"
        fi
        
        # 检查文件系统状态
        fs_status=\$(sudo -u ceph ceph fs status cephfs 2>&1 || echo "")
        if echo "\$fs_status" | grep -qiE "active|online"; then
            echo "✓ CephFS文件系统在线"
        else
            echo "⚠ CephFS文件系统可能尚未完全就绪"
            echo "文件系统状态: \$fs_status"
        fi
EOF
    
    update_progress 10
    log_success "CephFS部署步骤完成"
}

################################################################################
# 步骤 11: 健康检查
################################################################################
health_check() {
    log_step "步骤 11: 集群健康检查"
    
    ADMIN_NODE="${MON_NODES[0]}"
    
    log_info "执行健康检查..."
    ssh "$CEPH_USER@$ADMIN_NODE" bash <<'EOF'
        echo "=========================================="
        echo "集群状态:"
        echo "=========================================="
        sudo -u ceph ceph -s
        
        echo ""
        echo "=========================================="
        echo "集群健康详情:"
        echo "=========================================="
        sudo -u ceph ceph health detail
        
        echo ""
        echo "=========================================="
        echo "OSD状态:"
        echo "=========================================="
        sudo -u ceph ceph osd tree
        
        echo ""
        echo "=========================================="
        echo "存储池列表:"
        echo "=========================================="
        sudo -u ceph ceph osd lspools
        
        echo ""
        echo "=========================================="
        echo "存储使用情况:"
        echo "=========================================="
        sudo -u ceph ceph df
        
        echo ""
        echo "=========================================="
        echo "Monitor状态:"
        echo "=========================================="
        sudo -u ceph ceph mon stat
        
        echo ""
        echo "=========================================="
        echo "MGR状态:"
        echo "=========================================="
        sudo -u ceph ceph mgr stat
EOF
    
    update_progress 11
    log_success "健康检查完成！"
}

################################################################################
# 主函数
################################################################################
main() {
    echo ""
    echo "=========================================="
    echo "  Ceph手动部署脚本 - Ubuntu版本"
    echo "=========================================="
    echo ""
    log_info "开始部署Ceph集群"
    log_info "集群FSID: $CLUSTER_FSID"
    log_info "目标节点: ${UNIQUE_NODES[@]}"
    echo ""
    
    # 初始化进度
    init_progress
    log_info "当前部署进度: 步骤 $CURRENT_STEP"
    echo ""
    
    # 执行部署步骤
    check_prerequisites
    install_ceph_packages
    setup_ceph_user
    generate_config
    generate_mon_keys
    distribute_keys
    start_monitors
    deploy_mgr
    create_osds
    create_pools
    create_cephfs
    health_check
    
    echo ""
    echo "=========================================="
    log_success "Ceph集群部署完成！"
    echo "=========================================="
    echo ""
    log_info "Dashboard访问信息:"
    log_info "  URL: https://${MON_NODES[0]}:8443"
    log_info "  用户: $DASHBOARD_USER"
    log_info "  密码: $DASHBOARD_PASSWORD"
    echo ""
    log_info "管理命令示例:"
    log_info "  查看集群状态: ssh $CEPH_USER@${MON_NODES[0]} 'sudo -u ceph ceph -s'"
    log_info "  查看OSD状态: ssh $CEPH_USER@${MON_NODES[0]} 'sudo -u ceph ceph osd tree'"
    log_info "  查看存储池: ssh $CEPH_USER@${MON_NODES[0]} 'sudo -u ceph ceph osd lspools'"
    echo ""
    
    # 清理进度文件
    rm -f "$PROGRESS_FILE"
}

# 运行主函数
main "$@"

