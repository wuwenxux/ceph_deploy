#!/bin/bash

################################################################################
# 前置条件准备脚本
# 用于准备Ceph部署所需的前置条件：
# 0. 修改主机名（确保每个节点有唯一的主机名，避免CRUSH map混淆）
# 1. 配置ubuntu用户的SSH密钥认证
# 2. 配置ubuntu用户的无密码sudo权限
# 3. 创建ceph用户（密码: ceph）
# 4. 配置ceph用户的SSH密钥认证
# 5. 配置ceph用户的无密码sudo权限
# 6. 配置ceph节点之间的SSH互通
# 7. 安装ceph相关包
# 8. 配置时间同步
################################################################################

set -e

# 颜色定义
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

# 日志函数
log_info() {
    echo -e "${BLUE}[INFO]$(date '+ %Y-%m-%d %H:%M:%S') - $1${NC}"
}

log_success() {
    echo -e "${GREEN}[SUCCESS]$(date '+ %Y-%m-%d %H:%M:%S') - $1${NC}"
}

log_warning() {
    echo -e "${YELLOW}[WARNING]$(date '+ %Y-%m-%d %H:%M:%S') - $1${NC}"
}

log_error() {
    echo -e "${RED}[ERROR]$(date '+ %Y-%m-%d %H:%M:%S') - $1${NC}"
}

log_step() {
    echo ""
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo -e "${BLUE}$1${NC}"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
}

# 加载配置
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ -f "$SCRIPT_DIR/config.sh" ]; then
    source "$SCRIPT_DIR/config.sh"
else
    log_error "配置文件 config.sh 不存在！"
    exit 1
fi

# 获取唯一节点列表
ALL_NODES=("${MON_NODES[@]}" "${OSD_NODES[@]}" "${MGR_NODES[@]}")
UNIQUE_NODES=($(echo "${ALL_NODES[@]}" | tr ' ' '\n' | sort -u | tr '\n' ' '))

################################################################################
# SSH连接优化配置
################################################################################

# 创建SSH控制目录用于连接复用
SSH_CONTROL_DIR="$HOME/.ssh/controlmasters"
mkdir -p "$SSH_CONTROL_DIR" 2>/dev/null || true

# SSH优化参数（统一使用，加速连接）
# - ControlMaster: 启用连接复用，后续连接复用已建立的连接
# - ControlPath: 控制套接字路径
# - ControlPersist: 保持控制连接10分钟
# - GSSAPIAuthentication: 禁用GSSAPI认证（避免延迟）
# - StrictHostKeyChecking: 不检查主机密钥（自动化场景）
# - ConnectTimeout: 连接超时5秒（快速失败）
# - ServerAliveInterval: 每30秒发送保活包
# - ServerAliveCountMax: 最多3次保活失败后断开
SSH_OPTS_BASE="-o ControlMaster=auto -o ControlPath=$SSH_CONTROL_DIR/%r@%h:%p -o ControlPersist=600"
SSH_OPTS_BASE="$SSH_OPTS_BASE -o GSSAPIAuthentication=no"
SSH_OPTS_BASE="$SSH_OPTS_BASE -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null"
SSH_OPTS_BASE="$SSH_OPTS_BASE -o ConnectTimeout=5 -o ServerAliveInterval=30 -o ServerAliveCountMax=3"
SSH_OPTS_BASE="$SSH_OPTS_BASE -o BatchMode=yes"

# 清理函数：在脚本退出时清理SSH控制连接
cleanup_ssh_connections() {
    # 在清理过程中禁用错误退出，避免清理失败影响脚本退出
    set +e
    echo "清理SSH控制连接..." >&2
    for node in "${UNIQUE_NODES[@]}"; do
        # 清理ubuntu用户的连接
        ssh -o ControlPath="$SSH_CONTROL_DIR/ubuntu@$node:22" -O exit ubuntu@$node &>/dev/null || true
        # 清理ceph用户的连接
        ssh -o ControlPath="$SSH_CONTROL_DIR/ceph@$node:22" -O exit ceph@$node &>/dev/null || true
    done
    set -e
}

# 注册退出时清理
trap cleanup_ssh_connections EXIT INT TERM

# SSH辅助函数：统一使用优化参数
# 用法: ssh_cmd <user> <node> <command> [timeout]
ssh_cmd() {
    local user="$1"
    local node="$2"
    local cmd="$3"
    local timeout="${4:-30}"

    # 临时禁用 set -e，避免SSH失败导致脚本退出
    set +e
    timeout "$timeout" ssh $SSH_OPTS_BASE "$user@$node" "$cmd" 2>&1
    local exit_code=$?
    set -e
    return $exit_code
}

# SSH执行脚本函数：统一使用优化参数
# 用法: ssh_exec <user> <node> <heredoc_content> [timeout]
ssh_exec() {
    local user="$1"
    local node="$2"
    local script_content="$3"
    local timeout="${4:-30}"

    # 临时禁用 set -e，避免SSH失败导致脚本退出
    set +e
    timeout "$timeout" ssh $SSH_OPTS_BASE "$user@$node" bash <<EOF 2>&1
$script_content
EOF
    local exit_code=$?
    # 不恢复 set -e，让调用者决定是否启用
    # 这样在命令替换中不会因为非零退出码导致脚本退出
    return $exit_code
}

################################################################################
# 前置检查
################################################################################
log_step "前置检查"

# 检查是否为root用户
if [ "$EUID" -eq 0 ]; then
    log_error "请不要使用root用户运行此脚本！"
    exit 1
fi
log_success "用户检查通过（非root用户）"

# 检查本地sudo权限
log_info "检查本地sudo权限..."
if ! sudo -n true 2>/dev/null; then
    log_error "当前用户需要无密码sudo权限"
    log_info "请配置sudo权限："
    log_info "  echo '$USER ALL=(ALL) NOPASSWD: ALL' | sudo tee /etc/sudoers.d/$USER"
    log_info "  sudo chmod 440 /etc/sudoers.d/$USER"
    exit 1
fi
log_success "本地sudo权限检查通过"

# 检查网络连接（本地）
log_info "检查本地网络连接..."
if ! ping -c 1 -W 3 8.8.8.8 &>/dev/null && ! ping -c 1 -W 3 archive.ubuntu.com &>/dev/null; then
    log_warning "本地网络连接检查失败，但继续执行（可能在内网环境）"
else
    log_success "本地网络连接正常"
fi

# 检查节点网络连通性
log_info "检查节点网络连通性..."
NODE_CONNECTIVITY_OK=true
for node in "${UNIQUE_NODES[@]}"; do
    log_info "  检查节点 $node..."
    if ping -c 1 -W 3 "$node" &>/dev/null; then
        log_success "    节点 $node 网络连通"
    else
        log_error "    无法ping通节点: $node"
        NODE_CONNECTIVITY_OK=false
    fi
done

if [ "$NODE_CONNECTIVITY_OK" = "false" ]; then
    log_error "部分节点网络不通，请检查网络连接后重试"
    exit 1
fi

log_success "所有节点网络连通性检查通过"

echo ""
echo "=========================================="
echo "  Ceph部署前置条件准备脚本"
echo "=========================================="
echo ""
echo "目标节点："
for node in "${UNIQUE_NODES[@]}"; do
    echo "  - $node"
done
echo ""
echo "将准备以下前置条件："
echo "  0. 修改主机名（node1, node2, node3）"
echo "  1. ubuntu用户的SSH密钥认证和sudo权限"
echo "  2. 创建ceph用户（密码: ceph）"
echo "  3. ceph用户的SSH密钥认证和sudo权限"
echo "  4. 配置ceph节点之间的SSH互通"
echo "  5. 安装ceph相关包"
echo "  6. 配置时间同步"
echo ""
echo "主机名映射规则："
for i in "${!UNIQUE_NODES[@]}"; do
    echo "  ${UNIQUE_NODES[$i]} -> node$((i+1))"
done
echo ""

read -p "按Enter继续，或Ctrl+C取消..."
echo ""

################################################################################
# 步骤0: 修改主机名（确保每台机器有唯一的主机名）
################################################################################
log_step "步骤0: 修改主机名"

log_info "检查并修改主机名（避免所有节点主机名相同导致CRUSH map混淆）..."
echo ""

# 根据IP地址确定主机名
declare -A IP_TO_HOSTNAME
for i in "${!UNIQUE_NODES[@]}"; do
    node="${UNIQUE_NODES[$i]}"
    hostname="node$((i+1))"
    IP_TO_HOSTNAME[$node]="$hostname"
done

for node in "${UNIQUE_NODES[@]}"; do
    target_hostname="${IP_TO_HOSTNAME[$node]}"
    
    log_info "配置节点 $node..."
    log_info "  目标主机名: $target_hostname"
    
    # 获取当前主机名
    set +e
    CURRENT_HOSTNAME=$(timeout 10 ssh -o ConnectTimeout=5 -o BatchMode=yes -o StrictHostKeyChecking=no \
        ubuntu@$node "hostname" 2>/dev/null)
    SSH_EXIT=$?
    set -e
    
    if [ $SSH_EXIT -ne 0 ]; then
        log_warning "  无法连接到节点 $node，跳过主机名修改"
        log_info "  提示: 请确保已完成步骤1（SSH密钥配置）或手动修改主机名"
        log_info "  手动修改命令: ssh ubuntu@$node"
        log_info "    sudo hostnamectl set-hostname $target_hostname"
        log_info "    sudo sed -i 's/^127.0.1.1.*/127.0.1.1\t$target_hostname/' /etc/hosts"
        continue
    fi
    
    CURRENT_HOSTNAME=$(echo "$CURRENT_HOSTNAME" | tr -d '[:space:]')
    
    if [ "$CURRENT_HOSTNAME" = "$target_hostname" ]; then
        log_success "  主机名已正确设置为: $target_hostname"
        continue
    fi
    
    log_info "  当前主机名: $CURRENT_HOSTNAME"
    log_info "  修改主机名: $CURRENT_HOSTNAME -> $target_hostname"
    
    # 修改主机名
    set +e
    RESULT=$(ssh -o BatchMode=yes -o StrictHostKeyChecking=no ubuntu@$node bash <<EOF 2>&1
        set -e
        # 使用 hostnamectl 设置主机名
        sudo hostnamectl set-hostname "$target_hostname"
        
        # 更新 /etc/hosts 文件
        sudo sed -i "s/^127.0.1.1.*/127.0.1.1\t$target_hostname/" /etc/hosts
        
        # 如果 /etc/hosts 中没有 127.0.1.1 条目，添加它
        if ! grep -q "^127.0.1.1" /etc/hosts; then
            echo "127.0.1.1\t$target_hostname" | sudo tee -a /etc/hosts > /dev/null
        fi
        
        # 验证主机名
        NEW_HOSTNAME=\$(hostname)
        if [ "\$NEW_HOSTNAME" = "$target_hostname" ]; then
            echo "SUCCESS"
        else
            echo "FAILED: hostname is \$NEW_HOSTNAME"
        fi
EOF
    )
    RESULT_EXIT=$?
    set -e
    
    if [ $RESULT_EXIT -eq 0 ] && echo "$RESULT" | grep -q "SUCCESS"; then
        log_success "  主机名已修改为: $target_hostname"
        
        # 验证
        sleep 1
        NEW_NAME=$(ssh -o BatchMode=yes -o StrictHostKeyChecking=no ubuntu@$node "hostname" 2>/dev/null)
        if [ "$NEW_NAME" = "$target_hostname" ]; then
            log_success "  验证成功: 主机名为 $target_hostname"
        else
            log_warning "  验证失败: 主机名为 $NEW_NAME（期望: $target_hostname）"
        fi
    else
        log_error "  主机名修改失败"
        if [ -n "$RESULT" ]; then
            log_info "  错误信息: $(echo "$RESULT" | head -3 | tr '\n' ' ')"
        fi
        log_info "  请手动修改主机名:"
        log_info "    ssh ubuntu@$node"
        log_info "    sudo hostnamectl set-hostname $target_hostname"
        log_info "    sudo sed -i 's/^127.0.1.1.*/127.0.1.1\t$target_hostname/' /etc/hosts"
    fi
done

log_success "主机名配置完成"
echo ""
echo "主机名映射:"
for node in "${UNIQUE_NODES[@]}"; do
    hostname="${IP_TO_HOSTNAME[$node]}"
    current=$(ssh -o BatchMode=yes -o StrictHostKeyChecking=no ubuntu@$node "hostname" 2>/dev/null || echo "无法连接")
    echo "  $node -> $hostname (当前: $current)"
done
echo ""

################################################################################
# 步骤1: 配置ubuntu用户的SSH密钥认证
################################################################################
log_step "步骤1: 配置ubuntu用户的SSH密钥认证"

# 检查本地SSH密钥
if [ ! -f ~/.ssh/id_rsa ] && [ ! -f ~/.ssh/id_ed25519 ] && [ ! -f ~/.ssh/id_ecdsa ]; then
    log_warning "未找到SSH密钥，正在生成..."
    ssh-keygen -t rsa -b 4096 -f ~/.ssh/id_rsa -N "" -q
    log_success "SSH密钥已生成: ~/.ssh/id_rsa.pub"
fi

# 确定使用的密钥文件
SSH_KEY_FILE=""
if [ -f ~/.ssh/id_rsa.pub ]; then
    SSH_KEY_FILE=~/.ssh/id_rsa.pub
elif [ -f ~/.ssh/id_ed25519.pub ]; then
    SSH_KEY_FILE=~/.ssh/id_ed25519.pub
elif [ -f ~/.ssh/id_ecdsa.pub ]; then
    SSH_KEY_FILE=~/.ssh/id_ecdsa.pub
fi

if [ -z "$SSH_KEY_FILE" ]; then
    log_error "未找到SSH公钥文件"
    exit 1
fi

log_info "使用SSH公钥: $SSH_KEY_FILE"

# 确保.ssh目录权限正确
mkdir -p ~/.ssh
chmod 700 ~/.ssh
if [ -f ~/.ssh/id_rsa ]; then
    chmod 600 ~/.ssh/id_rsa
fi

# 配置每个节点的SSH密钥
for node in "${UNIQUE_NODES[@]}"; do
    log_info "配置节点 $node..."
    
    # 测试是否已经配置
    if ssh $SSH_OPTS_BASE ubuntu@$node "echo 'OK'" &>/dev/null; then
        log_success "  节点 $node 已配置SSH密钥，跳过"
        continue
    fi
    
    # 添加主机密钥
    ssh-keygen -R "$node" 2>/dev/null || true
    ssh-keyscan -H "$node" >> ~/.ssh/known_hosts 2>/dev/null || true
    
    log_info "  复制SSH密钥到 ubuntu@$node..."
    log_warning "  请输入ubuntu用户的密码:"
    
    if ssh-copy-id -o StrictHostKeyChecking=no -i "$SSH_KEY_FILE" ubuntu@$node 2>&1; then
        log_success "  SSH密钥已复制到 $node"
        
        # 验证连接
        if ssh $SSH_OPTS_BASE ubuntu@$node "echo 'SSH OK'" &>/dev/null; then
            log_success "  SSH密钥认证验证成功"
        else
            log_warning "  SSH密钥认证验证失败"
        fi
    else
        log_error "  SSH密钥复制失败"
    fi
done

################################################################################
# 步骤2: 配置ubuntu用户的无密码sudo权限
################################################################################
log_step "步骤2: 配置ubuntu用户的无密码sudo权限"

for node in "${UNIQUE_NODES[@]}"; do
    log_info "配置节点 $node..."
    
    # 检查sudo权限
    if ssh $SSH_OPTS_BASE ubuntu@$node "sudo -n true" &>/dev/null; then
        log_success "  节点 $node 已配置无密码sudo，跳过"
        continue
    fi
    
    log_info "  配置无密码sudo..."
    if ssh -o BatchMode=yes ubuntu@$node bash <<'EOF' 2>&1
        echo 'ubuntu ALL=(ALL) NOPASSWD: ALL' | sudo tee /etc/sudoers.d/ubuntu
        sudo chmod 440 /etc/sudoers.d/ubuntu
        echo "SUCCESS"
EOF
    then
        # 验证sudo权限
        sleep 1
        if ssh -o BatchMode=yes ubuntu@$node "sudo -n true" &>/dev/null; then
            log_success "  无密码sudo配置成功"
        else
            log_warning "  sudo配置可能失败，需要手动验证"
        fi
    else
        log_warning "  无法自动配置sudo权限"
        log_info "  请手动在节点 $node 上执行："
        log_info "    ssh ubuntu@$node"
        log_info "    echo 'ubuntu ALL=(ALL) NOPASSWD: ALL' | sudo tee /etc/sudoers.d/ubuntu"
        log_info "    sudo chmod 440 /etc/sudoers.d/ubuntu"
    fi
done

################################################################################
# 步骤3: 创建ceph用户
################################################################################
log_step "步骤3: 创建ceph用户（密码: ceph）"

for node in "${UNIQUE_NODES[@]}"; do
    log_info "检查节点 $node 上的用户 $CEPH_USER..."
    
    USER_CREATED=false
    
    # 先检查SSH连接是否可用（使用优化参数）
    log_info "  测试SSH连接..."
    SSH_TEST_START=$(date +%s)
    # 临时禁用 set -e，避免SSH测试失败导致脚本退出
    set +e
    SSH_TEST_RESULT=$(timeout 15 ssh $SSH_OPTS_BASE ubuntu@$node "echo 'test'" 2>&1)
    SSH_TEST_CODE=$?
    set -e
    SSH_TEST_END=$(date +%s)
    SSH_TEST_TIME=$((SSH_TEST_END - SSH_TEST_START))
    
    if [ $SSH_TEST_CODE -ne 0 ]; then
        log_warning "  SSH连接测试失败（错误代码: $SSH_TEST_CODE，用时: ${SSH_TEST_TIME}秒），但继续尝试创建用户..."
        log_info "  如果创建失败，请确保步骤1已完成（配置ubuntu用户的SSH密钥）"
    else
        log_success "  SSH连接正常（用时: ${SSH_TEST_TIME}秒）"
    fi
    
    # 使用ubuntu用户创建ceph用户（即使SSH测试失败也尝试）
    log_info "  正在创建/更新用户..."
    # 临时禁用 set -e，避免SSH失败导致脚本退出
    set +e
    RESULT=$(ssh_exec ubuntu "$node" "
        if ! sudo id ceph &>/dev/null 2>&1; then
            sudo useradd -m -s /bin/bash ceph 2>&1
            echo \"ceph:ceph\" | sudo chpasswd 2>&1
            echo \"CREATED\"
        else
            echo \"ceph:ceph\" | sudo chpasswd 2>&1
            echo \"EXISTS_UPDATED\"
        fi
" 60)
    SSH_EXIT_CODE=$?
    # 重新启用 set -e
    set -e
    
    if [ $SSH_EXIT_CODE -eq 0 ] && [ -n "$RESULT" ]; then
        if echo "$RESULT" | grep -q "CREATED"; then
            log_success "  用户 $CEPH_USER 创建成功，密码已设置为: ceph"
            USER_CREATED=true
        elif echo "$RESULT" | grep -q "EXISTS_UPDATED"; then
            log_success "  用户 $CEPH_USER 已存在，密码已更新为: ceph"
            USER_CREATED=true
        else
            log_warning "  执行结果异常，可能用户已存在但密码更新失败"
            log_info "  结果: $(echo "$RESULT" | head -3 | tr '\n' ' ')"
            # 检查用户是否真的存在
            if ssh $SSH_OPTS_BASE ubuntu@$node "sudo id $CEPH_USER" &>/dev/null; then
                log_success "  用户 $CEPH_USER 存在"
                USER_CREATED=true
            fi
        fi

        # 如果用户创建成功，立即配置SSH密钥认证
        if [ "$USER_CREATED" = "true" ]; then
            log_info "  配置 $CEPH_USER 用户的SSH密钥认证..."

            # 复制SSH密钥到ceph用户
            PUB_KEY=$(cat "$SSH_KEY_FILE")

            # 获取ceph用户的实际home目录
            CEPH_HOME=$(ssh $SSH_OPTS_BASE ubuntu@$node "sudo getent passwd $CEPH_USER | cut -d: -f6" 2>/dev/null || echo "")

            if [ -z "$CEPH_HOME" ]; then
                log_error "  无法获取ceph用户的home目录"
                USER_CREATED=false
            else
                log_info "  ceph用户home目录: $CEPH_HOME"

                # 配置SSH密钥认证
                SSH_KEY_RESULT=$(ssh $SSH_OPTS_BASE ubuntu@$node bash <<EOF 2>&1
                    CEPH_USER="$CEPH_USER"
                    CEPH_HOME="$CEPH_HOME"
                    PUB_KEY='$PUB_KEY'

                    # 确保home目录存在并设置正确权限
                    if [ -d "\$CEPH_HOME" ]; then
                        sudo chmod 755 "\$CEPH_HOME"
                        sudo chown \$CEPH_USER:\$CEPH_USER "\$CEPH_HOME"
                    else
                        echo "ERROR: Home目录不存在: \$CEPH_HOME"
                        echo "FAILED"
                        exit 0
                    fi

                    # 确保.ssh目录存在并设置正确权限
                    sudo mkdir -p "\$CEPH_HOME/.ssh"
                    sudo chmod 700 "\$CEPH_HOME/.ssh"
                    sudo chown \$CEPH_USER:\$CEPH_USER "\$CEPH_HOME/.ssh"

                    # 检查密钥是否已存在，避免重复添加
                    KEY_EXISTS=false
                    if [ -f "\$CEPH_HOME/.ssh/authorized_keys" ]; then
                        if grep -Fxq "\$PUB_KEY" "\$CEPH_HOME/.ssh/authorized_keys" 2>/dev/null; then
                            KEY_EXISTS=true
                        fi
                    fi

                    if [ "\$KEY_EXISTS" = "false" ]; then
                        # 添加密钥
                        echo "\$PUB_KEY" | sudo tee -a "\$CEPH_HOME/.ssh/authorized_keys" > /dev/null
                        echo "" | sudo tee -a "\$CEPH_HOME/.ssh/authorized_keys" > /dev/null
                    fi

                    # 设置正确的权限和所有权
                    sudo chmod 600 "\$CEPH_HOME/.ssh/authorized_keys"
                    sudo chown \$CEPH_USER:\$CEPH_USER "\$CEPH_HOME/.ssh/authorized_keys"

                    echo "SUCCESS"
EOF
                )

                if echo "$SSH_KEY_RESULT" | grep -q "SUCCESS"; then
                    log_success "  SSH密钥认证配置成功"

                    # 验证SSH连接
                    sleep 1
                    if ssh $SSH_OPTS_BASE "$CEPH_USER@$node" "echo 'SSH OK'" &>/dev/null; then
                        log_success "  SSH密钥认证验证成功"
                    else
                        log_warning "  SSH密钥认证验证失败"
                    fi
                else
                    log_error "  SSH密钥认证配置失败"
                    log_info "  错误信息: $(echo "$SSH_KEY_RESULT" | head -3 | tr '\n' ' ')"
                    USER_CREATED=false
                fi
            fi
        fi
    else
        if [ $SSH_EXIT_CODE -eq 124 ]; then
            log_error "  SSH连接超时（10秒）"
        else
            log_error "  执行失败，错误代码: $SSH_EXIT_CODE"
            if [ -n "$RESULT" ]; then
                log_info "  错误信息: $(echo "$RESULT" | head -5 | tr '\n' ' ')"
            fi
        fi
    fi
    
    if [ "$USER_CREATED" = "false" ]; then
        log_warning "  无法自动创建/更新用户 $CEPH_USER"
        log_info "  请手动在节点 $node 上执行："
        log_info "    ssh ubuntu@$node"
        log_info "    sudo useradd -m -s /bin/bash $CEPH_USER"
        log_info "    echo '$CEPH_USER:ceph' | sudo chpasswd"
    fi
done

################################################################################
# 步骤4: 配置公共节点到所有节点的ceph用户免密登录
################################################################################
log_step "步骤4: 配置公共节点到所有节点的ceph用户免密登录"

log_info "使用ssh-copy-id配置公共节点到所有节点的ceph用户免密登录..."

for node in "${UNIQUE_NODES[@]}"; do
    log_info "配置节点 $node..."
    
    # 测试SSH连接
    if ssh $SSH_OPTS_BASE "$CEPH_USER@$node" "echo 'SSH OK'" &>/dev/null; then
        log_success "  公共节点 → $CEPH_USER@$node SSH连接正常，跳过"
        continue
    fi
    
    # SSH连接失败，使用ssh-copy-id配置
    log_info "  使用ssh-copy-id配置 $CEPH_USER@$node..."
    log_warning "  请输入ceph用户的密码（密码: ceph）:"
    
    set +e
    SSH_COPY_RESULT=$(ssh-copy-id -o StrictHostKeyChecking=no -i "$SSH_KEY_FILE" "$CEPH_USER@$node" 2>&1)
    SSH_COPY_EXIT=$?
    set -e
    
    if [ $SSH_COPY_EXIT -eq 0 ]; then
        log_success "  SSH密钥已复制到 $CEPH_USER@$node"
        
        # 验证SSH连接
        sleep 1
        if ssh $SSH_OPTS_BASE "$CEPH_USER@$node" "echo 'SSH OK'" &>/dev/null; then
            log_success "  公共节点 → $CEPH_USER@$node SSH免密登录配置成功"
        else
            log_warning "  ssh-copy-id成功但SSH连接验证失败"
            log_info "  请手动验证：ssh $CEPH_USER@$node 'echo OK'"
        fi
    else
        log_warning "  ssh-copy-id失败，尝试手动配置..."
        log_info "  错误信息: $(echo "$SSH_COPY_RESULT" | head -3 | tr '\n' ' ')"
        
        # 尝试通过ubuntu用户手动配置
        CEPH_HOME=$(ssh $SSH_OPTS_BASE ubuntu@$node "sudo getent passwd $CEPH_USER | cut -d: -f6" 2>/dev/null || echo "")
        PUB_KEY=$(cat "$SSH_KEY_FILE" 2>/dev/null || echo "")
        
        if [ -n "$CEPH_HOME" ] && [ -n "$PUB_KEY" ]; then
            log_info "  通过ubuntu用户手动配置..."
            # 将公钥内容通过heredoc传递，避免特殊字符问题
            MANUAL_RESULT=$(ssh $SSH_OPTS_BASE ubuntu@$node bash <<EOF 2>&1
                CEPH_USER="$CEPH_USER"
                CEPH_HOME="$CEPH_HOME"
                
                # 将公钥内容写入临时文件
                cat > /tmp/pub_key_temp.pub << 'PUB_KEY_EOF'
$PUB_KEY
PUB_KEY_EOF
                
                PUB_KEY_CONTENT=\$(cat /tmp/pub_key_temp.pub)

                # 确保.ssh目录存在
                sudo mkdir -p "\$CEPH_HOME/.ssh" 2>/dev/null || true
                sudo chmod 700 "\$CEPH_HOME/.ssh" 2>/dev/null || true
                sudo chown \$CEPH_USER:\$CEPH_USER "\$CEPH_HOME/.ssh" 2>/dev/null || true

                # 创建authorized_keys文件（如果不存在）
                if [ ! -f "\$CEPH_HOME/.ssh/authorized_keys" ]; then
                    sudo touch "\$CEPH_HOME/.ssh/authorized_keys"
                    sudo chmod 600 "\$CEPH_HOME/.ssh/authorized_keys"
                    sudo chown \$CEPH_USER:\$CEPH_USER "\$CEPH_HOME/.ssh/authorized_keys"
                fi

                # 检查并添加密钥（避免重复）
                if ! sudo -u \$CEPH_USER grep -Fxq "\$PUB_KEY_CONTENT" "\$CEPH_HOME/.ssh/authorized_keys" 2>/dev/null; then
                    echo "\$PUB_KEY_CONTENT" | sudo tee -a "\$CEPH_HOME/.ssh/authorized_keys" > /dev/null
                    sudo -u \$CEPH_USER sort -u "\$CEPH_HOME/.ssh/authorized_keys" -o "\$CEPH_HOME/.ssh/authorized_keys.tmp" 2>/dev/null || true
                    if [ -f "\$CEPH_HOME/.ssh/authorized_keys.tmp" ]; then
                        sudo mv "\$CEPH_HOME/.ssh/authorized_keys.tmp" "\$CEPH_HOME/.ssh/authorized_keys" 2>/dev/null || true
                    fi
                fi

                # 确保权限和所有者正确
                sudo chmod 600 "\$CEPH_HOME/.ssh/authorized_keys" 2>/dev/null || true
                sudo chown \$CEPH_USER:\$CEPH_USER "\$CEPH_HOME/.ssh/authorized_keys" 2>/dev/null || true
                
                # 验证authorized_keys文件是否有内容
                AUTH_LINES=\$(sudo -u \$CEPH_USER wc -l < "\$CEPH_HOME/.ssh/authorized_keys" 2>/dev/null || echo '0')
                if [ "\$AUTH_LINES" -eq 0 ]; then
                    echo "ERROR: authorized_keys is empty"
                    rm -f /tmp/pub_key_temp.pub
                    exit 1
                fi
                
                # 清理临时文件
                rm -f /tmp/pub_key_temp.pub

        echo "SUCCESS"
EOF
    )
    
            if echo "$MANUAL_RESULT" | grep -q "SUCCESS"; then
                log_success "  手动配置成功"
                
                # 验证authorized_keys文件内容
                VERIFY_AUTH=$(ssh $SSH_OPTS_BASE ubuntu@$node "
                    CEPH_USER=\"$CEPH_USER\"
                    CEPH_HOME=\"$CEPH_HOME\"
                    AUTH_LINES=\$(sudo -u \$CEPH_USER wc -l < \"\$CEPH_HOME/.ssh/authorized_keys\" 2>/dev/null || echo '0')
                    echo \"VERIFY: authorized_keys has \$AUTH_LINES lines\"
                " 10)
                
                if echo "$VERIFY_AUTH" | grep -q "VERIFY.*[1-9]"; then
                    log_success "  验证成功：authorized_keys包含公钥"
                else
                    log_warning "  验证失败：authorized_keys可能为空"
                fi
                
                sleep 1
                if ssh $SSH_OPTS_BASE "$CEPH_USER@$node" "echo 'SSH OK'" &>/dev/null; then
                    log_success "  公共节点 → $CEPH_USER@$node SSH免密登录配置成功"
                else
                    log_warning "  配置完成但SSH连接验证失败"
                    log_info "  请手动验证：ssh $CEPH_USER@$node 'echo OK'"
        fi
    else
                log_error "  手动配置也失败"
                log_info "  请手动执行："
        log_info "    ssh ubuntu@$node"
                log_info "    sudo mkdir -p $CEPH_HOME/.ssh && sudo chmod 700 $CEPH_HOME/.ssh"
                log_info "    sudo bash -c 'echo \"$(echo "$PUB_KEY" | head -c 50)...\" >> $CEPH_HOME/.ssh/authorized_keys'"
                log_info "    sudo chmod 600 $CEPH_HOME/.ssh/authorized_keys"
                log_info "    sudo chown -R $CEPH_USER:$CEPH_USER $CEPH_HOME/.ssh"
            fi
        else
            log_error "  无法获取必要信息进行手动配置"
        fi
    fi
done

################################################################################
# 步骤5: 配置ceph用户的无密码sudo权限
################################################################################
log_step "步骤5: 配置ceph用户的无密码sudo权限"

for node in "${UNIQUE_NODES[@]}"; do
    log_info "配置节点 $node..."
    
    # 检查sudo权限
    if ssh $SSH_OPTS_BASE "$CEPH_USER@$node" "sudo -n true" &>/dev/null; then
        log_success "  节点 $node 已配置无密码sudo，跳过"
        continue
    fi
    
    log_info "  配置无密码sudo..."
    
    # 使用ubuntu用户（已有sudo权限）来配置ceph用户的sudo权限
    # 使用 || true 防止SSH失败导致脚本退出
    RESULT=$(ssh_exec ubuntu "$node" "
        set +e  # 在heredoc中禁用set -e，避免exit导致问题
        # 创建sudoers配置文件
        SUDOERS_FILE=\"/etc/sudoers.d/$CEPH_USER\"
        SUDOERS_LINE=\"$CEPH_USER ALL=(ALL) NOPASSWD: ALL\"

        # 检查文件是否已存在
        if [ -f \"\$SUDOERS_FILE\" ]; then
            echo \"文件已存在，检查内容...\"
            if grep -q \"^$CEPH_USER.*NOPASSWD\" \"\$SUDOERS_FILE\" 2>/dev/null; then
                echo \"配置已存在，更新权限...\"
            else
                echo \"文件存在但内容不同，备份并更新...\"
                sudo cp \"\$SUDOERS_FILE\" \"\${SUDOERS_FILE}.bak\" 2>/dev/null || true
            fi
        fi

        # 写入配置
        if ! echo \"\$SUDOERS_LINE\" | sudo tee \"\$SUDOERS_FILE\" > /dev/null 2>&1; then
            echo \"ERROR: 无法写入sudoers文件\"
            echo \"FAILED\"
            exit 0  # 使用exit 0避免触发set -e
        fi

        # 设置正确的权限（必须是440）
        if ! sudo chmod 440 \"\$SUDOERS_FILE\" 2>/dev/null; then
            echo \"ERROR: 无法设置文件权限\"
            echo \"FAILED\"
            exit 0
        fi

        # 验证文件内容
        if ! grep -q \"^$CEPH_USER.*NOPASSWD\" \"\$SUDOERS_FILE\" 2>/dev/null; then
            echo \"ERROR: 文件内容验证失败\"
            echo \"FAILED\"
            exit 0
        fi

        # 验证sudoers文件语法（使用visudo -c）
        if sudo visudo -c -f \"\$SUDOERS_FILE\" &>/dev/null 2>&1; then
            echo \"SUCCESS\"
        else
            echo \"ERROR: sudoers文件语法错误\"
            sudo visudo -c -f \"\$SUDOERS_FILE\" 2>&1 || true
            echo \"FAILED\"
            exit 0
        fi
" 60)
    
    # 检查配置结果
    if [ -z "$RESULT" ] || ! echo "$RESULT" | grep -qE "(SUCCESS|FAILED)"; then
        log_warning "  无法连接到节点或执行配置命令失败"
        if [ -n "$RESULT" ]; then
        log_info "  错误信息: $(echo "$RESULT" | head -3 | tr '\n' ' ')"
        fi
        log_info "  请检查SSH连接: ssh ubuntu@$node"
        log_info "  然后手动配置sudo权限："
        log_info "    echo '$CEPH_USER ALL=(ALL) NOPASSWD: ALL' | sudo tee /etc/sudoers.d/$CEPH_USER"
        log_info "    sudo chmod 440 /etc/sudoers.d/$CEPH_USER"
    elif echo "$RESULT" | grep -q "FAILED"; then
        log_warning "  配置sudo权限失败"
        log_info "  错误信息:"
        echo "$RESULT" | grep -E "(ERROR|FAILED)" | while IFS= read -r line; do
            log_info "    $line"
        done
        log_info "  请手动在节点 $node 上执行："
        log_info "    ssh ubuntu@$node"
        log_info "    echo '$CEPH_USER ALL=(ALL) NOPASSWD: ALL' | sudo tee /etc/sudoers.d/$CEPH_USER"
        log_info "    sudo chmod 440 /etc/sudoers.d/$CEPH_USER"
        log_info "    sudo visudo -c -f /etc/sudoers.d/$CEPH_USER  # 验证语法"
    elif echo "$RESULT" | grep -q "SUCCESS"; then
        # 验证sudo权限（增加等待时间和重试机制）
        sleep 2
        log_info "  验证sudo权限（最多等待60秒，会重试）..."
        
        # 尝试多次验证，每次等待更长时间
        SUDO_VERIFIED=false
        for attempt in 1 2 3; do
            if [ $attempt -gt 1 ]; then
                log_info "    第 ${attempt} 次尝试..."
                sleep 3
            fi
            
            if timeout 60 ssh -o ConnectTimeout=30 -o ServerAliveInterval=5 -o ServerAliveCountMax=12 \
                -o BatchMode=yes -o StrictHostKeyChecking=no \
                "$CEPH_USER@$node" "sudo -n true" &>/dev/null; then
            log_success "  无密码sudo配置成功"
                SUDO_VERIFIED=true
                break
            fi
        done
        
        if [ "$SUDO_VERIFIED" = "false" ]; then
            log_warning "  sudo验证失败或超时，但配置可能已成功"
            log_info "  可以稍后手动验证: ssh $CEPH_USER@$node 'sudo -n true'"
        fi
    else
        log_warning "  无法自动配置sudo权限"
        log_info "  错误信息:"
        echo "$RESULT" | while IFS= read -r line; do
            log_info "    $line"
        done | head -10
        
        log_info "  请手动在节点 $node 上执行："
        log_info "    ssh ubuntu@$node"
        log_info "    echo '$CEPH_USER ALL=(ALL) NOPASSWD: ALL' | sudo tee /etc/sudoers.d/$CEPH_USER"
        log_info "    sudo chmod 440 /etc/sudoers.d/$CEPH_USER"
        log_info "    sudo visudo -c -f /etc/sudoers.d/$CEPH_USER  # 验证语法"
    fi
done

################################################################################
# 步骤6: 配置ceph节点之间的SSH互通
################################################################################
log_step "步骤6: 配置ceph节点之间的SSH互通"

# 第一步：在每个节点生成SSH密钥（如果没有）
log_info "步骤6.1: 在每个节点生成SSH密钥..."
for node in "${UNIQUE_NODES[@]}"; do
    log_info "  配置节点 $node..."
    # 临时禁用 set -e，避免 ssh_exec 失败导致脚本退出
    set +e
    RESULT=$(ssh_exec ubuntu "$node" "
        CEPH_USER=\"$CEPH_USER\"
        CEPH_HOME=\$(sudo getent passwd \$CEPH_USER | cut -d: -f6)

        # 检查SSH密钥是否已存在
        if sudo -u \$CEPH_USER test -f \$CEPH_HOME/.ssh/id_rsa; then
            echo \"EXISTS\"
        else
            # 生成SSH密钥
            sudo -u \$CEPH_USER ssh-keygen -t rsa -b 4096 -N '' -f \$CEPH_HOME/.ssh/id_rsa -q
            sudo chmod 700 \$CEPH_HOME/.ssh
            sudo chmod 600 \$CEPH_HOME/.ssh/id_rsa 2>/dev/null || true
            sudo chmod 644 \$CEPH_HOME/.ssh/id_rsa.pub 2>/dev/null || true
            echo \"GENERATED\"
        fi
" 30)
    ssh_exit_code=$?
    set -e
    if echo "$RESULT" | grep -q "GENERATED"; then
        log_success "    SSH密钥已生成"
    elif echo "$RESULT" | grep -q "EXISTS"; then
        log_success "    SSH密钥已存在"
    else
        log_warning "    无法生成/检查SSH密钥"
        if [ -n "$ssh_exit_code" ] && [ "$ssh_exit_code" -ne 0 ]; then
            log_warning "    SSH连接失败（退出码: $ssh_exit_code）"
            log_warning "    错误信息: $RESULT"
        fi
    fi
done

# 重新收集所有节点的公钥（包括刚生成的）
log_info "步骤6.1.5: 重新收集所有节点的公钥..."
rm -f /tmp/all_ssh_keys.pub
for node in "${UNIQUE_NODES[@]}"; do
    log_info "  收集 $node 的公钥..."
    # 直接通过ubuntu用户读取ceph用户的公钥，避免SSH认证循环问题
    # 先获取ceph用户的home目录，然后尝试多个可能的路径
    set +e
    PUB_KEY=$(timeout 20 ssh $SSH_OPTS_BASE ubuntu@$node "
        CEPH_USER=\"$CEPH_USER\"
        # 获取ceph用户的home目录
        CEPH_HOME=\$(sudo getent passwd \$CEPH_USER | cut -d: -f6 2>/dev/null || echo '')
        
        # 尝试多个可能的路径
        if [ -n \"\$CEPH_HOME\" ]; then
            # 优先使用从getent获取的home目录
            sudo cat \"\$CEPH_HOME/.ssh/id_rsa.pub\" 2>/dev/null
        else
            # 如果无法获取home目录，尝试常见路径
            sudo cat /var/lib/ceph/.ssh/id_rsa.pub 2>/dev/null || \
            sudo cat /home/ceph/.ssh/id_rsa.pub 2>/dev/null || \
            echo ''
        fi
    " 2>&1)
    SSH_EXIT=$?
    set -e
    
    # 检查是否成功获取公钥（公钥应该以ssh-rsa、ssh-ed25519或ssh-ecdsa开头）
    if [ $SSH_EXIT -eq 0 ] && [ -n "$PUB_KEY" ] && echo "$PUB_KEY" | grep -qE "^(ssh-rsa|ssh-ed25519|ssh-ecdsa|ecdsa-sha2)"; then
        # 去除可能的错误信息，只保留公钥内容
        CLEAN_KEY=$(echo "$PUB_KEY" | grep -E "^(ssh-rsa|ssh-ed25519|ssh-ecdsa|ecdsa-sha2)" | head -1)
        if [ -n "$CLEAN_KEY" ]; then
            echo "$CLEAN_KEY" >> /tmp/all_ssh_keys.pub
            log_success "    公钥已收集"
        else
            log_warning "    无法收集公钥（公钥格式不正确）"
            log_info "    输出: $(echo "$PUB_KEY" | head -3 | tr '\n' ' ')"
        fi
    else
        log_warning "    无法收集公钥"
        if [ $SSH_EXIT -ne 0 ]; then
            log_info "    SSH连接失败（退出码: $SSH_EXIT）"
        fi
        if [ -n "$PUB_KEY" ]; then
            log_info "    输出信息: $(echo "$PUB_KEY" | head -3 | tr '\n' ' ')"
        fi
    fi
done

if [ -f /tmp/all_ssh_keys.pub ] && [ -s /tmp/all_ssh_keys.pub ]; then
    log_success "  已重新收集所有公钥"

    # 第三步：将所有公钥分发到每个节点（使用ssh-copy-id）
log_info "步骤6.3: 分发公钥到所有节点（使用ssh-copy-id）..."

    # 清理SSH控制连接，确保使用新的连接
    log_info "  清理SSH控制连接..."
    cleanup_ssh_connections

    # 读取所有公钥内容
    if [ -f /tmp/all_ssh_keys.pub ] && [ -s /tmp/all_ssh_keys.pub ]; then
        if [ -z "$(cat /tmp/all_ssh_keys.pub | head -1)" ]; then
            log_warning "  公钥内容为空，跳过分发"
        else
            # 为每个目标节点配置所有公钥
            for target_node in "${UNIQUE_NODES[@]}"; do
                log_info "  配置节点 $target_node..."

                # 临时禁用set -e，避免错误导致脚本退出
                set +e
                
                # 将公钥文件复制到目标节点，然后使用ssh-copy-id添加
                # 先确保目标节点的.ssh目录存在
                PREPARE_RESULT=$(ssh_exec ubuntu "$target_node" "
                    set +e
                    CEPH_USER=\"$CEPH_USER\"
                    CEPH_HOME=\$(sudo getent passwd \$CEPH_USER | cut -d: -f6)
                    
                    if [ -z \"\$CEPH_HOME\" ]; then
                        echo \"ERROR: Cannot find ceph user home\"
                        echo \"FAILED\"
                        exit 0
                    fi
                    
                    # 确保.ssh目录存在且权限正确
                    sudo mkdir -p \$CEPH_HOME/.ssh 2>/dev/null || true
                    sudo chown -R \$CEPH_USER:\$CEPH_USER \$CEPH_HOME/.ssh 2>/dev/null || true
                    sudo chmod 700 \$CEPH_HOME/.ssh 2>/dev/null || true
                    
                    echo \"PREPARED\"
                " 30)
                
                if ! echo "$PREPARE_RESULT" | grep -q "PREPARED"; then
                    log_warning "    无法准备目标节点环境"
                    log_info "    错误信息: $(echo "$PREPARE_RESULT" | grep -E "(ERROR|FAILED)" | head -2 | tr '\n' ' ')"
                    set -e
                    continue
                fi
                
                # 将公钥文件复制到目标节点
                TEMP_KEY_FILE="/tmp/all_ssh_keys_$(date +%s).pub"
                scp -o ConnectTimeout=10 -o StrictHostKeyChecking=no -o BatchMode=yes \
                    /tmp/all_ssh_keys.pub ubuntu@${target_node}:${TEMP_KEY_FILE} >/dev/null 2>&1
                
                if [ $? -ne 0 ]; then
                    log_warning "    无法复制公钥文件到目标节点"
                    set -e
                    continue
                fi
                
                # 在目标节点上使用ssh-copy-id添加所有公钥
                RESULT=$(ssh_exec ubuntu "$target_node" "
                    set +e
                    CEPH_USER=\"$CEPH_USER\"
                    CEPH_HOME=\$(sudo getent passwd \$CEPH_USER | cut -d: -f6)
                    TEMP_KEY_FILE=\"$TEMP_KEY_FILE\"
                    
                    if [ -z \"\$CEPH_HOME\" ] || [ ! -f \"\$TEMP_KEY_FILE\" ]; then
                        echo \"ERROR: Missing ceph home or temp key file\"
                        echo \"FAILED\"
                        rm -f \$TEMP_KEY_FILE 2>/dev/null || true
                        exit 0
                    fi
                    
                    # 确保.ssh目录存在
                    sudo mkdir -p \$CEPH_HOME/.ssh 2>/dev/null || true
                    sudo chown -R \$CEPH_USER:\$CEPH_USER \$CEPH_HOME/.ssh 2>/dev/null || true
                    sudo chmod 700 \$CEPH_HOME/.ssh 2>/dev/null || true
                    
                    # 确保authorized_keys文件存在（如果不存在则创建）
                    if [ ! -f \$CEPH_HOME/.ssh/authorized_keys ]; then
                        sudo touch \$CEPH_HOME/.ssh/authorized_keys 2>/dev/null || true
                        sudo chown \$CEPH_USER:\$CEPH_USER \$CEPH_HOME/.ssh/authorized_keys 2>/dev/null || true
                        sudo chmod 600 \$CEPH_HOME/.ssh/authorized_keys 2>/dev/null || true
                    fi
                    
                    # 备份现有的authorized_keys
                    if [ -f \$CEPH_HOME/.ssh/authorized_keys ]; then
                        sudo cp \$CEPH_HOME/.ssh/authorized_keys \$CEPH_HOME/.ssh/authorized_keys.bak 2>/dev/null || true
                    fi
                    
                    # 使用ssh-copy-id添加公钥（逐行处理，每个公钥单独处理）
                    SUCCESS_COUNT=0
                    FAILED_COUNT=0
                    SKIPPED_COUNT=0
                    
                    # 创建临时目录存放单个公钥文件
                    TEMP_SSH_DIR=\"/tmp/ssh_copy_id_temp_\$\$\"
                    mkdir -p \$TEMP_SSH_DIR
                    chmod 700 \$TEMP_SSH_DIR
                    
                    # 为每个公钥使用ssh-copy-id添加
                    while IFS= read -r pub_key_line; do
                        if [ -n \"\$pub_key_line\" ] && ! echo \"\$pub_key_line\" | grep -q \"^#\"; then
                            # 将单行公钥写入临时文件
                            SINGLE_KEY_FILE=\"\$TEMP_SSH_DIR/key_\$(echo \$pub_key_line | md5sum | cut -d' ' -f1).pub\"
                            echo \"\$pub_key_line\" > \$SINGLE_KEY_FILE
                            chmod 644 \$SINGLE_KEY_FILE
                            
                            # 检查公钥是否已存在（使用sudo检查文件）
                            KEY_EXISTS=false
                            if sudo test -f \$CEPH_HOME/.ssh/authorized_keys 2>/dev/null; then
                                if sudo grep -Fxq \"\$pub_key_line\" \$CEPH_HOME/.ssh/authorized_keys 2>/dev/null; then
                                    KEY_EXISTS=true
                                    SKIPPED_COUNT=\$((SKIPPED_COUNT + 1))
                                fi
                            fi
                            
                            if [ \"\$KEY_EXISTS\" = \"false\" ]; then
                                # 使用sudo ssh-copy-id添加公钥
                                # ssh-copy-id需要SSH连接到目标用户，我们使用localhost
                                # 注意：ssh-copy-id会尝试SSH连接，如果ceph用户没有密码或密钥可能失败
                                # 所以我们先尝试ssh-copy-id，如果失败则直接追加
                                
                                # 尝试使用ssh-copy-id（需要ceph用户可以SSH到localhost）
                                # 为了能够SSH，我们需要确保ceph用户有密钥或密码
                                # 如果ssh-copy-id失败，我们回退到直接追加的方式
                                
                                SSH_COPY_ID_SUCCESS=false
                                
                                # 方法1：尝试使用ssh-copy-id（如果环境支持）
                                # 注意：ssh-copy-id -f 选项可以强制添加，但需要SSH连接成功
                                # 由于ceph用户可能没有配置SSH密钥，我们使用特殊方法
                                
                                # 使用sudo ssh-copy-id添加公钥
                                # 语法：ssh-copy-id [-i identity_file] [user@]machine
                                # -f 选项：强制模式，不检查是否已存在
                                # 注意：ssh-copy-id需要SSH连接到目标用户，如果ceph用户没有密码可能失败
                                
                                # 尝试使用ssh-copy-id（使用-f强制模式）
                                sudo ssh-copy-id -i \$SINGLE_KEY_FILE -f \$CEPH_USER@localhost >/dev/null 2>&1
                                SSH_COPY_ID_EXIT=\$?
                                
                                if [ \$SSH_COPY_ID_EXIT -eq 0 ]; then
                                    # ssh-copy-id成功
                                    SUCCESS_COUNT=\$((SUCCESS_COUNT + 1))
                                else
                                    # ssh-copy-id失败（可能是因为ceph用户无法SSH到localhost）
                                    # 使用直接追加的方式（模拟ssh-copy-id的行为）
                                    # 这是ssh-copy-id的fallback方法，直接追加到authorized_keys
                                    
                                    # 确保authorized_keys文件存在（使用sudo创建和检查）
                                    if ! sudo test -f \$CEPH_HOME/.ssh/authorized_keys 2>/dev/null; then
                                        sudo touch \$CEPH_HOME/.ssh/authorized_keys 2>/dev/null || true
                                        sudo chown \$CEPH_USER:\$CEPH_USER \$CEPH_HOME/.ssh/authorized_keys 2>/dev/null || true
                                        sudo chmod 600 \$CEPH_HOME/.ssh/authorized_keys 2>/dev/null || true
                                    fi
                                    
                                    # 使用sudo追加公钥（确保有权限）
                                    sudo bash -c \"cat \$SINGLE_KEY_FILE >> \$CEPH_HOME/.ssh/authorized_keys\" 2>/dev/null
                                    if [ \$? -eq 0 ]; then
                                        # 确保权限正确（ssh-copy-id会设置这些权限）
                                        sudo chmod 600 \$CEPH_HOME/.ssh/authorized_keys 2>/dev/null || true
                                        sudo chown \$CEPH_USER:\$CEPH_USER \$CEPH_HOME/.ssh/authorized_keys 2>/dev/null || true
                                        SUCCESS_COUNT=\$((SUCCESS_COUNT + 1))
                                    else
                                        FAILED_COUNT=\$((FAILED_COUNT + 1))
                                    fi
                                fi
                            fi
                            
                            rm -f \$SINGLE_KEY_FILE 2>/dev/null || true
                        fi
                    done < \$TEMP_KEY_FILE
                    
                    # 清理临时目录
                    rm -rf \$TEMP_SSH_DIR 2>/dev/null || true
                    
                    # 确保文件权限和所有者正确（使用sudo检查文件）
                    sudo chown -R \$CEPH_USER:\$CEPH_USER \$CEPH_HOME/.ssh 2>/dev/null || true
                    sudo chmod 700 \$CEPH_HOME/.ssh 2>/dev/null || true
                    if sudo test -f \$CEPH_HOME/.ssh/authorized_keys 2>/dev/null; then
                        sudo chown \$CEPH_USER:\$CEPH_USER \$CEPH_HOME/.ssh/authorized_keys 2>/dev/null || true
                        sudo chmod 600 \$CEPH_HOME/.ssh/authorized_keys 2>/dev/null || true
                        # 去重并排序
                        sudo -u \$CEPH_USER sort -u \$CEPH_HOME/.ssh/authorized_keys -o \$CEPH_HOME/.ssh/authorized_keys.tmp 2>/dev/null || true
                        if sudo test -f \$CEPH_HOME/.ssh/authorized_keys.tmp 2>/dev/null; then
                            sudo mv \$CEPH_HOME/.ssh/authorized_keys.tmp \$CEPH_HOME/.ssh/authorized_keys 2>/dev/null || true
                            sudo chown \$CEPH_USER:\$CEPH_USER \$CEPH_HOME/.ssh/authorized_keys 2>/dev/null || true
                            sudo chmod 600 \$CEPH_HOME/.ssh/authorized_keys 2>/dev/null || true
                        fi
                    fi
                    
                    # 确保authorized_keys文件存在（最终检查，使用sudo检查文件）
                    if ! sudo test -f \$CEPH_HOME/.ssh/authorized_keys 2>/dev/null; then
                        sudo touch \$CEPH_HOME/.ssh/authorized_keys 2>/dev/null || true
                        sudo chown \$CEPH_USER:\$CEPH_USER \$CEPH_HOME/.ssh/authorized_keys 2>/dev/null || true
                        sudo chmod 600 \$CEPH_HOME/.ssh/authorized_keys 2>/dev/null || true
                    fi
                    
                    # 验证authorized_keys文件（使用sudo检查文件存在性）
                    if sudo test -f \$CEPH_HOME/.ssh/authorized_keys 2>/dev/null; then
                        AUTH_LINES=\$(sudo cat \$CEPH_HOME/.ssh/authorized_keys 2>/dev/null | grep -v \"^#\" | grep -v \"^$\" | wc -l || echo '0')
                        if [ \"\$AUTH_LINES\" -gt 0 ]; then
                            echo \"VERIFICATION: authorized_keys has \$AUTH_LINES lines (added: \$SUCCESS_COUNT, skipped: \$SKIPPED_COUNT, failed: \$FAILED_COUNT)\"
                            echo \"SUCCESS\"
                        else
                            echo \"ERROR: authorized_keys is empty after configuration (file exists but has no content)\"
                            echo \"FAILED\"
                        fi
                    else
                        echo \"ERROR: authorized_keys file not found after all attempts (path: \$CEPH_HOME/.ssh/authorized_keys)\"
                        echo \"FAILED\"
                    fi
                    
                    # 清理临时文件
                    rm -f \$TEMP_KEY_FILE 2>/dev/null || true
                " 60)
                
                ssh_exit_code=$?
                
                if echo "$RESULT" | grep -q "FAILED"; then
                    log_warning "    公钥添加失败"
                    log_info "    错误信息: $(echo "$RESULT" | grep -E "(ERROR|FAILED)" | head -3 | tr '\n' ' ')"
                elif echo "$RESULT" | grep -q "SUCCESS"; then
                    log_success "    公钥已添加"
                    # 提取验证信息
                    if echo "$RESULT" | grep -q "VERIFICATION"; then
                        VERIFY_INFO=$(echo "$RESULT" | grep "VERIFICATION" | sed 's/VERIFICATION: //')
                        log_success "    验证成功：$VERIFY_INFO"
                    fi
                else
                    log_warning "    无法添加公钥（未知错误）"
                    log_info "    输出信息: $(echo "$RESULT" | head -5 | tr '\n' ' ')"
                fi
                
                set -e
            done
        fi
    else
        log_warning "  没有可用的公钥文件，跳过公钥分发"
    fi
    
    # 第四步：添加known_hosts
    log_info "步骤6.4: 配置SSH主机密钥..."
    for source_node in "${UNIQUE_NODES[@]}"; do
        log_info "  配置节点 $source_node 的known_hosts..."
        # 使用ubuntu用户为ceph用户配置known_hosts
        # 临时禁用 set -e，避免SSH配置失败导致脚本退出
        set +e
        # 构建节点列表字符串
        NODE_LIST=""
        for node in "${UNIQUE_NODES[@]}"; do
            NODE_LIST="$NODE_LIST $node"
        done
        NODE_LIST=$(echo "$NODE_LIST" | sed 's/^ *//')

        RESULT=$(ssh_exec ubuntu "$source_node" "
            set +e  # 在远程脚本中禁用错误退出
            CEPH_USER=\"$CEPH_USER\"
            CEPH_HOME=\$(sudo getent passwd \$CEPH_USER | cut -d: -f6)
            NODE_LIST=\"$NODE_LIST\"
            SOURCE_NODE=\"$source_node\"

            if [ -z \"\$CEPH_HOME\" ]; then
                echo \"ERROR: Cannot find ceph user home\"
                echo \"FAILED\"
            else
                # 为所有目标节点添加known_hosts
                for target_node in \$NODE_LIST; do
                    if [ \"\$target_node\" != \"\$SOURCE_NODE\" ]; then
                        # 使用ssh-keyscan添加主机密钥
                        ssh-keyscan -H \$target_node >> /tmp/known_hosts_temp 2>/dev/null || true
                    fi
                done

                # 将收集的主机密钥添加到ceph用户的known_hosts
                sudo -u \$CEPH_USER bash << 'EOF_CEPH'
                    mkdir -p ~/.ssh
                    chmod 700 ~/.ssh
                    chown \$CEPH_USER:\$CEPH_USER ~/.ssh 2>/dev/null || true
                    if [ -f /tmp/known_hosts_temp ]; then
                        # 创建known_hosts文件（如果不存在）
                        touch ~/.ssh/known_hosts
                        cat /tmp/known_hosts_temp >> ~/.ssh/known_hosts
                        sort -u ~/.ssh/known_hosts -o ~/.ssh/known_hosts 2>/dev/null || true
                        # 确保文件权限正确
                        chmod 644 ~/.ssh/known_hosts
                        chown \$CEPH_USER:\$CEPH_USER ~/.ssh/known_hosts 2>/dev/null || true
                    fi
EOF_CEPH

                # 确保文件权限和所有者正确（双重保险）
                sudo chown -R \$CEPH_USER:\$CEPH_USER \$CEPH_HOME/.ssh 2>/dev/null || true
                sudo chmod 700 \$CEPH_HOME/.ssh 2>/dev/null || true
                if [ -f \$CEPH_HOME/.ssh/known_hosts ]; then
                    sudo chown \$CEPH_USER:\$CEPH_USER \$CEPH_HOME/.ssh/known_hosts 2>/dev/null || true
                    sudo chmod 644 \$CEPH_HOME/.ssh/known_hosts 2>/dev/null || true
                fi

                # 清理临时文件
                rm -f /tmp/known_hosts_temp

                echo \"SUCCESS\"
            fi
" 60)
        set -e

        if echo "$RESULT" | grep -q "SUCCESS"; then
            log_success "    known_hosts已更新"
        else
            log_warning "    无法更新known_hosts"
            log_info "    错误信息: $(echo "$RESULT" | head -3 | tr '\n' ' ')"
        fi
    done
    
    # 第四点五步：优化每个节点的SSH客户端配置
    log_info "步骤6.4.5: 优化SSH客户端配置（加速连接）..."
    for node in "${UNIQUE_NODES[@]}"; do
        log_info "  配置节点 $node 的SSH客户端..."
        RESULT=$(ssh_exec ubuntu "$node" "
            CEPH_USER=\"$CEPH_USER\"
            CEPH_HOME=\$(sudo getent passwd \$CEPH_USER | cut -d: -f6)
            
            # 创建.ssh目录和config文件
            sudo -u \$CEPH_USER bash << 'EOF_CEPH'
                mkdir -p ~/.ssh
                chmod 700 ~/.ssh
                
                # 创建或更新SSH config文件
                if [ ! -f ~/.ssh/config ]; then
                    touch ~/.ssh/config
                    chmod 600 ~/.ssh/config
                fi
                
                # 添加SSH优化配置（如果不存在）
                if ! grep -q \"^Host \*\" ~/.ssh/config; then
                    cat >> ~/.ssh/config << 'EOF_CONFIG'
Host *
    ControlMaster auto
    ControlPath ~/.ssh/controlmasters/%r@%h:%p
    ControlPersist 600
    GSSAPIAuthentication no
    StrictHostKeyChecking no
    UserKnownHostsFile ~/.ssh/known_hosts
    ConnectTimeout 5
    ServerAliveInterval 30
    ServerAliveCountMax 3
    BatchMode yes
EOF_CONFIG
                fi
                
                # 创建controlmasters目录
                mkdir -p ~/.ssh/controlmasters
                chmod 700 ~/.ssh/controlmasters
            EOF_CEPH
            
            echo \"SUCCESS\"
        " 30)
        
        if echo "$RESULT" | grep -q "SUCCESS"; then
            log_success "    SSH客户端配置已优化"
        else
            log_warning "    无法优化SSH客户端配置"
        fi
    done
    
    # 第五步：验证节点间SSH连接
    log_info "步骤6.5: 验证节点间SSH连接..."

    # 先进行基础检查：每个节点的基本SSH组件
    log_info "  基础检查：SSH组件状态..."
    for node in "${UNIQUE_NODES[@]}"; do
        log_info "    检查节点 $node 的SSH组件..."

        # 检查ceph用户是否存在和home目录
        BASIC_CHECK=$(ssh_exec ubuntu "$node" "
            CEPH_USER=\"$CEPH_USER\"
            echo \"=== 用户和home目录 ===\"
            sudo id \$CEPH_USER >/dev/null 2>&1 && echo \"用户存在: yes\" || echo \"用户存在: no\"
            CEPH_HOME=\$(sudo getent passwd \$CEPH_USER | cut -d: -f6 2>/dev/null || echo 'UNKNOWN')
            echo \"home目录: \$CEPH_HOME\"
            if [ -n \"\$CEPH_HOME\" ] && [ \"\$CEPH_HOME\" != 'UNKNOWN' ]; then
                echo \"目录存在: \$(sudo test -d \$CEPH_HOME && echo 'yes' || echo 'no')\"
                echo \"目录权限: \$(sudo stat -c '%a %U:%G' \$CEPH_HOME 2>/dev/null || echo 'N/A')\"
            fi
            echo \"\"
            echo \"=== SSH目录 ===\"
            if [ -n \"\$CEPH_HOME\" ] && [ \"\$CEPH_HOME\" != 'UNKNOWN' ]; then
                SSH_DIR=\"\$CEPH_HOME/.ssh\"
                echo \"SSH目录存在: \$(sudo test -d \$SSH_DIR && echo 'yes' || echo 'no')\"
                if sudo test -d \$SSH_DIR; then
                    echo \"SSH目录权限: \$(sudo stat -c '%a %U:%G' \$SSH_DIR)\"
                fi
            fi
        " 20)

        echo "$BASIC_CHECK" | while IFS= read -r line; do
            log_info "      $line"
        done

        # 检查SSH密钥文件
        KEY_CHECK=$(ssh_exec ubuntu "$node" "
            CEPH_USER=\"$CEPH_USER\"
            CEPH_HOME=\$(sudo getent passwd \$CEPH_USER | cut -d: -f6 2>/dev/null || echo 'UNKNOWN')
            echo \"=== SSH密钥文件 ===\"
            if [ -n \"\$CEPH_HOME\" ] && [ \"\$CEPH_HOME\" != 'UNKNOWN' ] && sudo test -d \$CEPH_HOME/.ssh; then
                echo \"id_rsa存在: \$(sudo test -f \$CEPH_HOME/.ssh/id_rsa && echo 'yes' || echo 'no')\"
                if sudo test -f \$CEPH_HOME/.ssh/id_rsa; then
                    echo \"id_rsa权限: \$(sudo stat -c '%a %U:%G' \$CEPH_HOME/.ssh/id_rsa)\"
                fi
                echo \"id_rsa.pub存在: \$(sudo test -f \$CEPH_HOME/.ssh/id_rsa.pub && echo 'yes' || echo 'no')\"
                if sudo test -f \$CEPH_HOME/.ssh/id_rsa.pub; then
                    echo \"id_rsa.pub权限: \$(sudo stat -c '%a %U:%G' \$CEPH_HOME/.ssh/id_rsa.pub)\"
                    echo \"公钥内容: \$(sudo head -c 50 \$CEPH_HOME/.ssh/id_rsa.pub 2>/dev/null || echo '无法读取')\"
                fi
            fi
        " 20)

        echo "$KEY_CHECK" | while IFS= read -r line; do
            log_info "      $line"
        done

        # 检查authorized_keys
        AUTH_CHECK=$(ssh_exec ubuntu "$node" "
            CEPH_USER=\"$CEPH_USER\"
            CEPH_HOME=\$(sudo getent passwd \$CEPH_USER | cut -d: -f6 2>/dev/null || echo 'UNKNOWN')
            echo \"=== authorized_keys ===\"
            if [ -n \"\$CEPH_HOME\" ] && [ \"\$CEPH_HOME\" != 'UNKNOWN' ] && sudo test -d \$CEPH_HOME/.ssh; then
                AUTH_FILE=\"\$CEPH_HOME/.ssh/authorized_keys\"
                echo \"authorized_keys存在: \$(sudo test -f \$AUTH_FILE && echo 'yes' || echo 'no')\"
                if sudo test -f \$AUTH_FILE; then
                    echo \"权限: \$(sudo stat -c '%a %U:%G' \$AUTH_FILE)\"
                    # 使用sudo cat读取文件内容（避免权限问题）
                    LINE_COUNT=\$(sudo cat \"\$AUTH_FILE\" 2>/dev/null | grep -v \"^#\" | grep -v \"^$\" | wc -l || echo '0')
                    echo \"行数: \$LINE_COUNT\"
                    if echo \"\$LINE_COUNT\" | grep -q '^[1-9][0-9]*$'; then
                        FIRST_LINE=\$(sudo cat \"\$AUTH_FILE\" 2>/dev/null | grep -v \"^#\" | grep -v \"^$\" | head -1 | cut -c1-50 || echo '无法读取')
                        echo \"第一行内容: \$FIRST_LINE\"
                        LAST_LINES=\$(sudo cat \"\$AUTH_FILE\" 2>/dev/null | grep -v \"^#\" | grep -v \"^$\" | tail -3 | cut -c1-50 || echo '无法读取')
                        echo \"最后几行内容: \$LAST_LINES\"
                    fi
                fi
            fi
        " 20)

        echo "$AUTH_CHECK" | while IFS= read -r line; do
            log_info "      $line"
        done

        # 检查known_hosts
        KNOWN_CHECK=$(ssh_exec ubuntu "$node" "
            CEPH_USER=\"$CEPH_USER\"
            CEPH_HOME=\$(sudo getent passwd \$CEPH_USER | cut -d: -f6 2>/dev/null || echo 'UNKNOWN')
            echo \"=== known_hosts ===\"
            if [ -n \"\$CEPH_HOME\" ] && [ \"\$CEPH_HOME\" != 'UNKNOWN' ] && sudo test -d \$CEPH_HOME/.ssh; then
                KNOWN_FILE=\"\$CEPH_HOME/.ssh/known_hosts\"
                echo \"known_hosts存在: \$(sudo test -f \$KNOWN_FILE && echo 'yes' || echo 'no')\"
                if sudo test -f \$KNOWN_FILE; then
                    # 使用sudo cat读取文件内容（避免权限问题）
                    LINE_COUNT=\$(sudo cat \"\$KNOWN_FILE\" 2>/dev/null | grep -v \"^#\" | grep -v \"^$\" | wc -l || echo '0')
                    echo \"行数: \$LINE_COUNT\"
                fi
            fi
        " 20)

        echo "$KNOWN_CHECK" | while IFS= read -r line; do
            log_info "      $line"
        done
    done

    inter_node_ok=true
    for source_node in "${UNIQUE_NODES[@]}"; do
        for target_node in "${UNIQUE_NODES[@]}"; do
            if [ "$source_node" != "$target_node" ]; then
                log_info "  检查 $source_node → $target_node..."

                # 第一步：检查从本地到source_node的连接
                log_info "    1. 检查本地 → $source_node..."
                set +e
                SOURCE_CONN=$(timeout 30 ssh -o ConnectTimeout=10 -o BatchMode=yes -o StrictHostKeyChecking=no \
                    "$CEPH_USER@$source_node" "echo 'SOURCE_OK'" 2>&1)
                SOURCE_EXIT=$?
                set -e

                if [ $SOURCE_EXIT -eq 0 ] && echo "$SOURCE_CONN" | grep -q "SOURCE_OK"; then
                    log_success "      本地 → $source_node 连接正常"

                    # 第二步：检查从source_node到target_node的连接
                    log_info "    2. 检查 $source_node → $target_node..."
                    set +e
                    TARGET_CONN=$(timeout 30 ssh -o ConnectTimeout=10 -o BatchMode=yes -o StrictHostKeyChecking=no \
                        "$CEPH_USER@$source_node" \
                        "ssh -o ConnectTimeout=10 -o BatchMode=yes -o StrictHostKeyChecking=no $CEPH_USER@$target_node 'echo TARGET_OK' 2>&1" 2>&1)
                    TARGET_EXIT=$?
                    set -e

                    if [ $TARGET_EXIT -eq 0 ] && echo "$TARGET_CONN" | grep -q "TARGET_OK"; then
                        log_success "      $source_node → $target_node SSH连接正常"
                    else
                        log_warning "      $source_node → $target_node SSH连接失败"
                        if [ -n "$TARGET_CONN" ]; then
                            log_info "      错误信息: $(echo "$TARGET_CONN" | head -2 | tr '\n' ' ')"
                        fi
                        inter_node_ok=false
                    fi
                else
                    log_warning "      本地 → $source_node 连接失败"
                    if [ -n "$SOURCE_CONN" ]; then
                        log_info "      错误信息: $(echo "$SOURCE_CONN" | head -2 | tr '\n' ' ')"
                    fi
                    inter_node_ok=false
                fi
            fi
        done
    done
    
    if [ "$inter_node_ok" = "true" ]; then
        log_success "所有ceph节点之间SSH互通正常"
    else
        log_warning "部分ceph节点之间SSH互通失败"
        
        # 第六步：修复失败的SSH连接
        log_info "步骤6.6: 修复失败的SSH连接..."
        
        # 第一步：强制重新生成所有节点的SSH密钥
        log_info "  强制重新生成所有节点的SSH密钥..."
        for node in "${UNIQUE_NODES[@]}"; do
            log_info "    配置节点 $node..."
            RESULT=$(ssh_exec ubuntu "$node" "
                CEPH_USER=\"$CEPH_USER\"
                CEPH_HOME=\$(sudo getent passwd \$CEPH_USER | cut -d: -f6)
                
                # 确保.ssh目录存在
                sudo mkdir -p \$CEPH_HOME/.ssh
                sudo chmod 700 \$CEPH_HOME/.ssh
                sudo chown \$CEPH_USER:\$CEPH_USER \$CEPH_HOME/.ssh
                
                # 强制重新生成SSH密钥
                sudo -u \$CEPH_USER rm -f \$CEPH_HOME/.ssh/id_rsa \$CEPH_HOME/.ssh/id_rsa.pub
                sudo -u \$CEPH_USER ssh-keygen -t rsa -b 4096 -N '' -f \$CEPH_HOME/.ssh/id_rsa -q
                sudo chmod 600 \$CEPH_HOME/.ssh/id_rsa
                sudo chmod 644 \$CEPH_HOME/.ssh/id_rsa.pub
                sudo chown \$CEPH_USER:\$CEPH_USER \$CEPH_HOME/.ssh/id_rsa*
                
                echo \"SUCCESS\"
            " 30)
            
            if echo "$RESULT" | grep -q "SUCCESS"; then
                log_success "      SSH密钥已重新生成"
            else
                log_warning "      无法重新生成SSH密钥"
            fi
        done
        
        # 第二步：收集所有节点的公钥
        log_info "  收集所有节点的公钥..."
        rm -f /tmp/all_ssh_keys.pub
        for node in "${UNIQUE_NODES[@]}"; do
            log_info "    收集 $node 的公钥..."
            PUB_KEY=$(timeout 20 ssh -o ConnectTimeout=10 -o ServerAliveInterval=5 -o ServerAliveCountMax=4 \
                -o BatchMode=yes -o StrictHostKeyChecking=no ubuntu@$node \
                "sudo cat /var/lib/ceph/.ssh/id_rsa.pub 2>/dev/null || sudo cat /home/ceph/.ssh/id_rsa.pub 2>/dev/null" 2>/dev/null || echo "")
            if [ -n "$PUB_KEY" ]; then
                echo "$PUB_KEY" >> /tmp/all_ssh_keys.pub
                log_success "      公钥已收集"
            else
                log_warning "      无法收集 $node 的公钥"
            fi
        done
        
        # 第三步：分发公钥到所有节点
        if [ -f /tmp/all_ssh_keys.pub ] && [ -s /tmp/all_ssh_keys.pub ]; then
            log_info "  分发公钥到所有节点..."
            # 先通过scp将公钥文件复制到每个节点
            for node in "${UNIQUE_NODES[@]}"; do
                log_info "    配置节点 $node..."
                # 配置authorized_keys - 直接通过heredoc传递公钥内容
                ALL_PUB_KEYS_REPAIR=$(cat /tmp/all_ssh_keys.pub 2>/dev/null || echo "")
                if [ -z "$ALL_PUB_KEYS_REPAIR" ]; then
                    log_warning "      无法读取公钥文件，跳过"
                    continue
                fi
                
                RESULT=$(ssh_exec ubuntu "$node" "
                    CEPH_USER=\"$CEPH_USER\"
                    CEPH_HOME=\$(sudo getent passwd \$CEPH_USER | cut -d: -f6)
                    
                    if [ -z \"\$CEPH_HOME\" ]; then
                        echo \"ERROR: Cannot find ceph user home\"
                        exit 1
                    fi

                    # 将公钥内容写入临时文件，确保ceph用户可以读取
                    cat > /tmp/all_ssh_keys_temp.pub << EOF_KEYS_REPAIR
$ALL_PUB_KEYS_REPAIR
EOF_KEYS_REPAIR
                    # 设置临时文件权限，确保ceph用户可以读取
                    chmod 644 /tmp/all_ssh_keys_temp.pub
                    
                    # 切换到ceph用户配置SSH密钥
                    sudo -u \$CEPH_USER bash << 'EOF_CEPH'
                        mkdir -p ~/.ssh
                        chmod 700 ~/.ssh
                        
                        # 备份现有的authorized_keys
                        if [ -f ~/.ssh/authorized_keys ]; then
                            cp ~/.ssh/authorized_keys ~/.ssh/authorized_keys.bak.\$(date +%s) 2>/dev/null || true
                        fi
                        
                        # 重新创建authorized_keys，包含所有公钥
                        if [ -f /tmp/all_ssh_keys_temp.pub ] && [ -r /tmp/all_ssh_keys_temp.pub ]; then
                            cat /tmp/all_ssh_keys_temp.pub > ~/.ssh/authorized_keys
                            sort -u ~/.ssh/authorized_keys -o ~/.ssh/authorized_keys 2>/dev/null || true
                            # 确保文件权限和所有者正确
                            chmod 600 ~/.ssh/authorized_keys
                            chown \$CEPH_USER:\$CEPH_USER ~/.ssh/authorized_keys 2>/dev/null || true
                        else
                            echo \"ERROR: 公钥文件不存在或不可读\"
                            exit 1
                        fi
                        # 确保.ssh目录权限正确
                        chmod 700 ~/.ssh
                        chown \$CEPH_USER:\$CEPH_USER ~/.ssh 2>/dev/null || true
                    EOF_CEPH
                    
                    # 确保文件权限和所有者正确（双重保险）
                    sudo chown -R \$CEPH_USER:\$CEPH_USER \$CEPH_HOME/.ssh 2>/dev/null || true
                    sudo chmod 700 \$CEPH_HOME/.ssh 2>/dev/null || true
                    if [ -f \$CEPH_HOME/.ssh/authorized_keys ]; then
                        sudo chown \$CEPH_USER:\$CEPH_USER \$CEPH_HOME/.ssh/authorized_keys 2>/dev/null || true
                        sudo chmod 600 \$CEPH_HOME/.ssh/authorized_keys 2>/dev/null || true
                    fi
                    
                    # 清理临时文件
                    rm -f /tmp/all_ssh_keys_temp.pub
                    
                    echo \"SUCCESS\"
                " 60)
                
                if echo "$RESULT" | grep -q "SUCCESS"; then
                    log_success "      公钥已重新分发"
                else
                    log_warning "      无法重新分发公钥"
                    log_info "      错误信息: $(echo "$RESULT" | head -3 | tr '\n' ' ')"
                fi
            done
            
            # 重新配置known_hosts
            log_info "  重新配置known_hosts..."
            for source_node in "${UNIQUE_NODES[@]}"; do
                log_info "    配置节点 $source_node 的known_hosts..."
                NODE_LIST=""
                for node in "${UNIQUE_NODES[@]}"; do
                    NODE_LIST="$NODE_LIST $node"
                done
                NODE_LIST=$(echo "$NODE_LIST" | sed 's/^ *//')
                
                RESULT=$(ssh_exec ubuntu "$source_node" "
                    set +e
                    CEPH_USER=\"$CEPH_USER\"
                    CEPH_HOME=\$(sudo getent passwd \$CEPH_USER | cut -d: -f6)
                    NODE_LIST=\"$NODE_LIST\"
                    SOURCE_NODE=\"$source_node\"
                    
                    # 为所有目标节点添加known_hosts
                    rm -f /tmp/known_hosts_temp
                    for target_node in \$NODE_LIST; do
                        if [ \"\$target_node\" != \"\$SOURCE_NODE\" ]; then
                            ssh-keyscan -H \$target_node >> /tmp/known_hosts_temp 2>/dev/null || true
                        fi
                    done
                    
                    # 将收集的主机密钥添加到ceph用户的known_hosts
                    sudo -u \$CEPH_USER bash << 'EOF_CEPH'
                        mkdir -p ~/.ssh
                        chmod 700 ~/.ssh
                        chown \$CEPH_USER:\$CEPH_USER ~/.ssh 2>/dev/null || true
                        if [ -f /tmp/known_hosts_temp ]; then
                            # 创建known_hosts文件（如果不存在）
                            touch ~/.ssh/known_hosts
                            cat /tmp/known_hosts_temp >> ~/.ssh/known_hosts
                            sort -u ~/.ssh/known_hosts -o ~/.ssh/known_hosts 2>/dev/null || true
                            # 确保文件权限正确
                            chmod 644 ~/.ssh/known_hosts
                            chown \$CEPH_USER:\$CEPH_USER ~/.ssh/known_hosts 2>/dev/null || true
                        fi
                    EOF_CEPH
                    
                    # 确保文件权限和所有者正确（双重保险）
                    sudo chown -R \$CEPH_USER:\$CEPH_USER \$CEPH_HOME/.ssh 2>/dev/null || true
                    sudo chmod 700 \$CEPH_HOME/.ssh 2>/dev/null || true
                    if [ -f \$CEPH_HOME/.ssh/known_hosts ]; then
                        sudo chown \$CEPH_USER:\$CEPH_USER \$CEPH_HOME/.ssh/known_hosts 2>/dev/null || true
                        sudo chmod 644 \$CEPH_HOME/.ssh/known_hosts 2>/dev/null || true
                    fi
                    
                    rm -f /tmp/known_hosts_temp
                    echo \"SUCCESS\"
                " 60)
                
                if echo "$RESULT" | grep -q "SUCCESS"; then
                    log_success "      known_hosts已更新"
                else
                    log_warning "      无法更新known_hosts"
                fi
            done
            
            # 再次验证SSH连接
            log_info "  再次验证SSH连接..."
            sleep 3
            
            # 先检查每个节点的authorized_keys配置
            log_info "  检查各节点的authorized_keys配置..."
            for node in "${UNIQUE_NODES[@]}"; do
                log_info "    检查节点 $node..."
                DIAG=$(ssh_exec ubuntu "$node" "
                    CEPH_USER=\"$CEPH_USER\"
                    CEPH_HOME=\$(sudo getent passwd \$CEPH_USER | cut -d: -f6)
                    echo \"authorized_keys行数: \$(sudo wc -l < \"\$CEPH_HOME/.ssh/authorized_keys\" 2>/dev/null || echo '0')\"
                    echo \"authorized_keys权限: \$(sudo stat -c '%a %U:%G' \$CEPH_HOME/.ssh/authorized_keys 2>/dev/null || echo 'N/A')\"
                    echo \"id_rsa存在: \$(sudo test -f \$CEPH_HOME/.ssh/id_rsa && echo 'yes' || echo 'no')\"
                    echo \"id_rsa.pub存在: \$(sudo test -f \$CEPH_HOME/.ssh/id_rsa.pub && echo 'yes' || echo 'no')\"
                " 20)
                echo "$DIAG" | while IFS= read -r line; do
                    log_info "      $line"
                done
            done
            
            # 验证SSH连接
            for source_node in "${UNIQUE_NODES[@]}"; do
                for target_node in "${UNIQUE_NODES[@]}"; do
                    if [ "$source_node" != "$target_node" ]; then
                        log_info "    验证 $source_node → $target_node..."
                        # 使用更详细的SSH命令进行测试
                        SSH_TEST=$(timeout 30 ssh -o ConnectTimeout=5 -o ServerAliveInterval=10 -o ServerAliveCountMax=3 \
                            -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
                            "$CEPH_USER@$source_node" \
                            "ssh -o ConnectTimeout=5 -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null $CEPH_USER@$target_node 'echo OK' 2>&1" 2>&1)
                        
                        if echo "$SSH_TEST" | grep -q "OK"; then
                            log_success "      $source_node → $target_node SSH连接正常"
                        else
                            log_warning "      $source_node → $target_node SSH连接失败"
                            # 显示错误信息的前几行
                            ERROR_MSG=$(echo "$SSH_TEST" | head -2 | tr '\n' ' ')
                            if [ -n "$ERROR_MSG" ]; then
                                log_info "      错误: $ERROR_MSG"
                            fi
                        fi
                    fi
                done
            done
        else
            log_warning "  无法收集公钥，跳过修复"
        fi
    fi
fi

# 清理临时文件
rm -f /tmp/all_ssh_keys.pub

################################################################################
# 步骤7: 安装ceph相关包
################################################################################
log_step "步骤7: 安装ceph相关包"

for node in "${UNIQUE_NODES[@]}"; do
    log_info "配置节点 $node..."
    
    # 检查是否已安装ceph
    CEPH_INSTALLED="NO"
    if timeout 30 ssh -o ConnectTimeout=15 -o ServerAliveInterval=5 -o ServerAliveCountMax=6 \
        -o BatchMode=yes -o StrictHostKeyChecking=no ubuntu@$node \
        "dpkg -l | grep -q '^ii.*ceph' && echo 'YES' || echo 'NO'" 2>/dev/null | grep -q "YES"; then
        CEPH_INSTALLED="YES"
    fi
    
    if [ "$CEPH_INSTALLED" = "YES" ]; then
        log_success "  ceph包已安装，跳过"
        continue
    fi
    
    log_info "  安装ceph相关包..."
    RESULT=$(timeout 300 ssh -o ConnectTimeout=30 -o ServerAliveInterval=10 -o ServerAliveCountMax=30 \
        -o BatchMode=yes -o StrictHostKeyChecking=no ubuntu@$node bash <<EOF 2>&1 || true
        set +e
        # 更新包列表
        sudo apt-get update -qq
        
        # 安装ceph相关包（与ubuntu_ceph_manual_deploy.sh保持一致）
        sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq \
            ceph \
            ceph-common \
            ceph-mon \
            ceph-osd \
            ceph-mgr \
            ceph-mds \
            radosgw \
            python3-rados \
            python3-rbd \
            python3-cephfs 2>&1
        
        if [ \$? -eq 0 ]; then
            echo "SUCCESS"
        else
            echo "FAILED"
        fi
EOF
    )
    
    if echo "$RESULT" | grep -q "SUCCESS"; then
        log_success "  ceph包安装成功"
    else
        log_warning "  ceph包安装可能失败"
        log_info "  错误信息: $(echo "$RESULT" | grep -E "(E:|错误|Error)" | head -5 | tr '\n' ' ')"
        log_info "  可以稍后手动安装: ssh ubuntu@$node 'sudo apt-get install -y ceph ceph-common ceph-mon ceph-osd ceph-mgr ceph-mds radosgw'"
    fi
done

################################################################################
# 步骤8: 配置时间同步
################################################################################
log_step "步骤8: 配置时间同步"

for node in "${UNIQUE_NODES[@]}"; do
    log_info "配置节点 $node..."
    
    RESULT=$(timeout 60 ssh -o ConnectTimeout=30 -o ServerAliveInterval=10 -o ServerAliveCountMax=12 \
        -o BatchMode=yes -o StrictHostKeyChecking=no ubuntu@$node bash <<EOF 2>&1 || true
        set +e
        # 检查chronyd是否已安装
        if ! command -v chronyd &>/dev/null; then
            sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq chrony 2>&1
        fi
        
        # 检测实际的服务名（可能是chrony或chronyd）
        CHRONY_SERVICE=""
        if systemctl list-unit-files | grep -q "^chrony.service"; then
            CHRONY_SERVICE="chrony"
        elif systemctl list-unit-files | grep -q "^chronyd.service"; then
            CHRONY_SERVICE="chronyd"
        else
            # 如果都找不到，尝试查找chrony相关的服务
            CHRONY_SERVICE=\$(systemctl list-unit-files | grep -i chrony | head -1 | awk '{print \$1}' | sed 's/\.service\$//' || echo "chrony")
        fi
        
        # 启动并启用chrony服务
        if [ -n "\$CHRONY_SERVICE" ]; then
            sudo systemctl enable "\$CHRONY_SERVICE" 2>&1 || true
            sudo systemctl start "\$CHRONY_SERVICE" 2>&1
        else
            # 如果找不到服务名，尝试直接启动chronyd命令
            sudo chronyd -d 2>&1 || true
        fi
        
        # 等待服务启动
        sleep 2
        
        # 同步时间
        sudo chronyd -q 2>&1 || sudo chrony -q 2>&1 || true
        
        # 检查服务状态（尝试多个可能的服务名）
        if sudo systemctl is-active --quiet chrony 2>/dev/null || \
           sudo systemctl is-active --quiet chronyd 2>/dev/null || \
           pgrep -x chronyd >/dev/null 2>&1; then
            echo "SUCCESS"
        else
            echo "FAILED"
        fi
EOF
    )
    
    if echo "$RESULT" | grep -q "SUCCESS"; then
        log_success "  时间同步服务已启动"
    else
        log_warning "  时间同步配置可能失败"
        log_info "  可以稍后手动配置: ssh ubuntu@$node 'sudo apt-get install -y chrony && sudo systemctl enable --now chrony'"
    fi
done

echo ""
echo "=========================================="
    log_success "所有前置条件准备完成！"
    echo "=========================================="
    echo ""
    echo "现在可以运行部署脚本："
    echo "  ./ubuntu_ceph_manual_deploy.sh"
    echo ""

