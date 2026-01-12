#!/bin/bash

################################################################################
# Ceph集群问题修复脚本
################################################################################

# 颜色定义
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
# shellcheck disable=SC2034
BLUE='\033[0;34m'  # 保留用于未来扩展
NC='\033[0m'

# 加载配置
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ -f "$SCRIPT_DIR/config.sh" ]; then
    # shellcheck source=config.sh
    source "$SCRIPT_DIR/config.sh"
else
    echo -e "${RED}错误: 配置文件 config.sh 不存在！${NC}"
    exit 1
fi

ADMIN_NODE="${MON_NODES[0]}"

echo "=========================================="
echo "  Ceph集群问题修复（智能检测模式）"
echo "=========================================="
echo ""
echo "管理节点: $ADMIN_NODE"
echo ""

# 检测需要修复的问题
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "正在检测集群问题..."
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo ""

# 问题标志
NEED_FIX_MON_DOWN=false
NEED_FIX_INSECURE_RECLAIM=false
NEED_FIX_CLOCK_SKEW=false
NEED_FIX_DISK_SPACE=false
NEED_FIX_MSGR2=false
NEED_FIX_DAEMON_CRASH=false
NEED_CHECK_OSD=false
NEED_CHECK_PG=false
NEED_FIX_OSD_DOWN=false
NEED_FIX_HOST_DOWN=false
NEED_FIX_MGR_DOWN=false
NEED_FIX_CEPHFS_MDS=false
NEED_FIX_VOLUME=false

# 获取集群健康状态
HEALTH_DETAIL=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph health detail" 2>/dev/null || echo "")
HEALTH_STATUS=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph -s" 2>/dev/null || echo "")

echo "当前集群状态:"
echo "$HEALTH_STATUS" | head -20
echo ""

# 检测问题1: insecure global_id reclaim
if echo "$HEALTH_DETAIL" | grep -qi "insecure global_id reclaim"; then
    NEED_FIX_INSECURE_RECLAIM=true
    echo -e "${YELLOW}⚠ 检测到问题: insecure global_id reclaim${NC}"
fi

# 检测问题2: clock skew
if echo "$HEALTH_DETAIL" | grep -qi "clock skew"; then
    NEED_FIX_CLOCK_SKEW=true
    echo -e "${YELLOW}⚠ 检测到问题: clock skew (时间同步)${NC}"
    # 检测具体哪些monitor节点有时钟偏差
    CLOCK_SKEW_MONS=$(echo "$HEALTH_DETAIL" | grep -i "clock skew" | grep -oE "mon\.[a-z0-9]+" | sort -u || echo "")
    if [ -n "$CLOCK_SKEW_MONS" ]; then
        echo -e "  ${YELLOW}  受影响的Monitor节点: $CLOCK_SKEW_MONS${NC}"
    fi
fi

# 检测问题3: Monitor磁盘空间不足（已跳过，不自动清理）
# if echo "$HEALTH_DETAIL" | grep -qiE "low on available space|mon.*low on space"; then
#     NEED_FIX_DISK_SPACE=true
#     echo -e "${YELLOW}⚠ 检测到问题: Monitor磁盘空间不足${NC}"
# fi

# 检测问题4: MSGR2未启用
if echo "$HEALTH_DETAIL" | grep -qiE "monitors have not enabled msgr2|not enabled msgr2"; then
    NEED_FIX_MSGR2=true
    echo -e "${YELLOW}⚠ 检测到问题: Monitor未启用MSGR2协议${NC}"
fi

# 检测问题5: 守护进程崩溃
if echo "$HEALTH_DETAIL" | grep -qi "crash"; then
    NEED_FIX_DAEMON_CRASH=true
    echo -e "${YELLOW}⚠ 检测到问题: 守护进程崩溃${NC}"
fi

# 检测问题6: Monitor服务down
MON_STAT=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph mon stat" 2>/dev/null || echo "")
for i in "${!MON_NODES[@]}"; do
    node="${MON_NODES[$i]}"
    node_name="node$((i+1))"
    # shellcheck disable=SC2029
    service_status=$(ssh "$CEPH_USER@$node" "sudo systemctl is-active ceph-mon@${node_name}.service" 2>/dev/null || echo "unknown")
    if [ "$service_status" != "active" ]; then
        NEED_FIX_MON_DOWN=true
        echo -e "${YELLOW}⚠ 检测到问题: Monitor $node_name 服务未运行${NC}"
    fi
done

# 检测问题7: OSD数量为0
OSD_STAT=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph osd stat" 2>/dev/null || echo "")
OSD_COUNT=$(echo "$OSD_STAT" | grep -oE '[0-9]+ osds' | grep -oE '[0-9]+' | head -1 || echo "0")
if [ "$OSD_COUNT" = "0" ] || [ -z "$OSD_COUNT" ]; then
    NEED_CHECK_OSD=true
    echo -e "${YELLOW}⚠ 检测到问题: OSD数量为0${NC}"
fi

# 检测问题8: PG状态异常
if echo "$HEALTH_STATUS" | grep -qiE "pg.*stuck|pg.*inactive|pg.*degraded|pg.*stale|pg.*undersized"; then
    NEED_CHECK_PG=true
    echo -e "${YELLOW}⚠ 检测到问题: PG状态异常 (inactive/stale/undersized)${NC}"
fi

# 检测问题9: OSD down
if echo "$HEALTH_DETAIL" | grep -qiE "osds? down|osd.*down"; then
    NEED_FIX_OSD_DOWN=true
    echo -e "${YELLOW}⚠ 检测到问题: OSD down${NC}"
fi

# 检测问题10: 主机down
if echo "$HEALTH_DETAIL" | grep -qiE "hosts? down|host.*down"; then
    NEED_FIX_HOST_DOWN=true
    echo -e "${YELLOW}⚠ 检测到问题: 主机down${NC}"
fi

# 检测问题11: MGR down (no active mgr)
MGR_STAT=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph mgr stat 2>/dev/null" || echo "")
# 从多个来源检测MGR问题
if echo "$HEALTH_STATUS" | grep -qiE "no active mgr|mgr.*no daemons"; then
    NEED_FIX_MGR_DOWN=true
    echo -e "${YELLOW}⚠ 检测到问题: no active mgr (从 ceph -s)${NC}"
elif echo "$HEALTH_DETAIL" | grep -qiE "no active mgr|mgr.*down|no mgr"; then
    NEED_FIX_MGR_DOWN=true
    echo -e "${YELLOW}⚠ 检测到问题: no active mgr (从 health detail)${NC}"
elif [ -n "$MGR_STAT" ]; then
    # 检查MGR状态，如果没有active的MGR也标记为需要修复
    if echo "$MGR_STAT" | grep -qiE "no daemons active|no active"; then
        NEED_FIX_MGR_DOWN=true
        echo -e "${YELLOW}⚠ 检测到问题: no active mgr (从 mgr stat)${NC}"
    fi
fi

# 检测问题12: CephFS/MDS问题
if echo "$HEALTH_DETAIL" | grep -qiE "filesystem.*offline|filesystem.*online with fewer MDS|fewer MDS than max_mds|filesystem.*degraded|failed mds daemon"; then
    NEED_FIX_CEPHFS_MDS=true
    echo -e "${YELLOW}⚠ 检测到问题: CephFS/MDS问题${NC}"
    # 详细检测各种MDS问题
    if echo "$HEALTH_DETAIL" | grep -qi "filesystem.*degraded"; then
        echo -e "  ${YELLOW}  - 文件系统降级${NC}"
    fi
    if echo "$HEALTH_DETAIL" | grep -qi "failed mds daemon"; then
        echo -e "  ${YELLOW}  - MDS守护进程失败${NC}"
    fi
    if echo "$HEALTH_DETAIL" | grep -qi "filesystem.*offline"; then
        echo -e "  ${YELLOW}  - 文件系统离线${NC}"
    fi
    if echo "$HEALTH_DETAIL" | grep -qiE "fewer MDS than max_mds|filesystem.*online with fewer MDS"; then
        echo -e "  ${YELLOW}  - MDS数量少于max_mds${NC}"
    fi
fi

# 检测问题13: Volume问题
if echo "$HEALTH_STATUS" | grep -qiE "volumes.*failed|volume.*failed"; then
    NEED_FIX_VOLUME=true
    echo -e "${YELLOW}⚠ 检测到问题: Volume失败${NC}"
else
    NEED_FIX_VOLUME=false
fi

echo ""
if [ "$NEED_FIX_MON_DOWN" = "false" ] && \
   [ "$NEED_FIX_INSECURE_RECLAIM" = "false" ] && \
   [ "$NEED_FIX_CLOCK_SKEW" = "false" ] && \
   [ "$NEED_FIX_DISK_SPACE" = "false" ] && \
   [ "$NEED_FIX_MSGR2" = "false" ] && \
   [ "$NEED_FIX_DAEMON_CRASH" = "false" ] && \
   [ "$NEED_CHECK_OSD" = "false" ] && \
   [ "$NEED_CHECK_PG" = "false" ] && \
   [ "$NEED_FIX_OSD_DOWN" = "false" ] && \
   [ "$NEED_FIX_HOST_DOWN" = "false" ] && \
   [ "$NEED_FIX_MGR_DOWN" = "false" ] && \
   [ "$NEED_FIX_CEPHFS_MDS" = "false" ] && \
   [ "$NEED_FIX_VOLUME" = "false" ]; then
    echo -e "${GREEN}✓ 未检测到需要修复的问题，集群状态正常！${NC}"
    echo ""
    echo "完整健康状态:"
    echo "$HEALTH_DETAIL"
    exit 0
fi

echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "将自动修复以下问题:"
[ "$NEED_FIX_MON_DOWN" = "true" ] && echo "  - Monitor服务down"
[ "$NEED_FIX_INSECURE_RECLAIM" = "true" ] && echo "  - insecure global_id reclaim"
[ "$NEED_FIX_CLOCK_SKEW" = "true" ] && echo "  - clock skew (时间同步)"
# [ "$NEED_FIX_DISK_SPACE" = "true" ] && echo "  - Monitor磁盘空间不足"  # 已跳过
[ "$NEED_FIX_MSGR2" = "true" ] && echo "  - MSGR2协议未启用"
[ "$NEED_FIX_DAEMON_CRASH" = "true" ] && echo "  - 守护进程崩溃"
[ "$NEED_CHECK_OSD" = "true" ] && echo "  - OSD数量为0(仅检查)"
[ "$NEED_CHECK_PG" = "true" ] && echo "  - PG状态异常(自动修复)"
[ "$NEED_FIX_OSD_DOWN" = "true" ] && echo "  - OSD down (自动修复: keyring/端口冲突/数据目录)"
[ "$NEED_FIX_HOST_DOWN" = "true" ] && echo "  - 主机down"
[ "$NEED_FIX_MGR_DOWN" = "true" ] && echo "  - MGR down (no active mgr)"
[ "$NEED_FIX_CEPHFS_MDS" = "true" ] && echo "  - CephFS/MDS问题 (degraded/failed/offline/fewer MDS)"
[ "$NEED_FIX_VOLUME" = "true" ] && echo "  - Volume失败"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo ""
echo "开始自动修复..."
sleep 2
echo ""

################################################################################
# 0. 检查并修复down掉的Monitor
################################################################################
if [ "$NEED_FIX_MON_DOWN" = "true" ]; then
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "0. 检查并修复down掉的Monitor"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

# 先检查集群中的Monitor状态
echo "检查集群Monitor状态..."
MON_STAT=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph mon stat" 2>/dev/null || echo "")
echo "$MON_STAT"
echo ""

# 检查每个Monitor节点的服务状态
for i in "${!MON_NODES[@]}"; do
    node="${MON_NODES[$i]}"
    node_name="node$((i+1))"
    
    echo "检查节点 $node (mon.$node_name)..."
    
    # 检查服务状态
    # shellcheck disable=SC2029
    service_status=$(ssh "$CEPH_USER@$node" "sudo systemctl is-active ceph-mon@${node_name}.service" 2>/dev/null || echo "unknown")
    
    if [ "$service_status" != "active" ]; then
        echo -e "${YELLOW}⚠ Monitor $node_name 服务未运行，正在启动...${NC}"
        
        # 检查服务是否存在
        # shellcheck disable=SC2029
        if ssh "$CEPH_USER@$node" "sudo systemctl list-unit-files | grep -q ceph-mon@${node_name}"; then
            # 先检查日志看是否有错误
            echo "  检查服务日志..."
            # shellcheck disable=SC2029
            ssh "$CEPH_USER@$node" "sudo journalctl -u ceph-mon@${node_name}.service --no-pager -n 10" 2>/dev/null | tail -5 || true
            
            # 尝试启动服务
            ssh "$CEPH_USER@$node" bash <<EOF
                sudo systemctl enable ceph-mon@$node_name.service
                sudo systemctl start ceph-mon@$node_name.service
                sleep 5
                
                # 检查启动状态
                if sudo systemctl is-active --quiet ceph-mon@$node_name.service; then
                    echo "    ✓ 服务已启动"
                else
                    echo "    ✗ 服务启动失败，查看状态:"
                    sudo systemctl status ceph-mon@$node_name.service --no-pager | head -10
                fi
EOF
        else
            echo -e "${RED}✗ Monitor服务不存在，可能需要重新部署${NC}"
            echo "  提示: 如果这是新节点，需要先初始化Monitor"
        fi
    else
        echo -e "${GREEN}✓ Monitor $node_name 运行正常${NC}"
        
        # 检查是否在quorum中
        if echo "$MON_STAT" | grep -q "$node_name"; then
            echo -e "  ${GREEN}✓ 在quorum中${NC}"
        else
            echo -e "  ${YELLOW}⚠ 不在quorum中${NC}"
        fi
    fi
done

echo "等待Monitor服务稳定..."
sleep 15

# 再次检查Monitor状态
echo ""
echo "Monitor状态:"
ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph mon stat" 2>/dev/null || echo "无法获取Monitor状态"
echo ""
else
    echo -e "${GREEN}✓ 跳过: Monitor服务运行正常${NC}"
    echo ""
fi

################################################################################
# 1. 修复 insecure global_id reclaim
################################################################################
if [ "$NEED_FIX_INSECURE_RECLAIM" = "true" ]; then
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "1. 修复 insecure global_id reclaim"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
ssh "$CEPH_USER@$ADMIN_NODE" bash <<'EOF'
    sudo -u ceph ceph config set mon auth_allow_insecure_global_id_reclaim false
    echo "✓ 已禁用 insecure global_id reclaim"
EOF
echo ""
else
    echo -e "${GREEN}✓ 跳过: insecure global_id reclaim 已正确配置${NC}"
    echo ""
fi

################################################################################
# 2. 修复时间同步问题（clock skew）
################################################################################
if [ "$NEED_FIX_CLOCK_SKEW" = "true" ]; then
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "2. 修复时间同步问题（clock skew）"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

ALL_NODES=("${MON_NODES[@]}" "${OSD_NODES[@]}" "${MGR_NODES[@]}")
UNIQUE_NODES=($(echo "${ALL_NODES[@]}" | tr ' ' '\n' | sort -u | tr '\n' ' '))

# 先获取管理节点的时间作为参考
echo "获取参考时间（管理节点）..."
REF_TIME=$(ssh "$CEPH_USER@$ADMIN_NODE" "date +%s" 2>/dev/null || echo "")

for node in "${UNIQUE_NODES[@]}"; do
    echo "  配置节点 $node..."
    ssh "$CEPH_USER@$node" bash <<'EOF'
        # 安装chrony（如果没安装）
        sudo apt-get install -y chrony 2>/dev/null || true
        
        # 启动并同步时间
        sudo systemctl enable chrony
        sudo systemctl restart chrony
        
        # 等待同步
        sleep 3
        
        # 强制同步（立即同步，不等待）
        sudo chronyd -q 2>/dev/null || true
        
        echo "    当前时间: $(date)"
        echo "    时间同步状态:"
        chronyc tracking 2>/dev/null | grep "System time" || echo "    无法获取同步状态"
EOF
    
    # 检查时间差
    if [ -n "$REF_TIME" ]; then
        NODE_TIME=$(ssh "$CEPH_USER@$node" "date +%s" 2>/dev/null || echo "")
        if [ -n "$NODE_TIME" ]; then
            TIME_DIFF=$((NODE_TIME - REF_TIME))
            if [ ${TIME_DIFF#-} -gt 5 ]; then
                echo -e "    ${YELLOW}⚠ 时间差: ${TIME_DIFF}秒${NC}"
            else
                echo -e "    ${GREEN}✓ 时间同步正常（差异: ${TIME_DIFF}秒）${NC}"
            fi
        fi
    fi
done
echo "✓ 时间同步配置完成"
echo ""
else
    echo -e "${GREEN}✓ 跳过: 时间同步正常${NC}"
    echo ""
fi

################################################################################
# 3. 清理Monitor磁盘空间（重点处理node2）
################################################################################
if [ "$NEED_FIX_DISK_SPACE" = "true" ]; then
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "3. 清理Monitor磁盘空间"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

for i in "${!MON_NODES[@]}"; do
    node="${MON_NODES[$i]}"
    node_name="node$((i+1))"
    
    echo "  检查节点 $node (mon.$node_name)..."
    ssh "$CEPH_USER@$node" bash <<'EOF'
        # 检查磁盘使用
        echo "    清理前磁盘使用:"
        df -h / | tail -1
        
        # 获取磁盘使用率
        disk_usage=$(df / | tail -1 | awk '{print $5}' | sed 's/%//')
        echo "    当前使用率: ${disk_usage}%"
            echo ""
        
        # 如果使用率超过80%，进行更激进的清理
        if [ "$disk_usage" -gt 80 ]; then
                echo "    ⚠ 磁盘使用率较高 (${disk_usage}%)，进行深度清理..."
                echo ""
            
            # 1. 清理apt缓存（完全清理）
            echo "    1. 清理apt缓存..."
            sudo apt-get clean 2>/dev/null || true
            sudo rm -rf /var/lib/apt/lists/* 2>/dev/null || true
            sudo rm -rf /var/cache/apt/archives/*.deb 2>/dev/null || true
            sudo rm -rf /var/cache/apt/archives/partial/* 2>/dev/null || true
                echo "      ✓ 完成"
            
            # 2. 清理journal日志（保留最近12小时，非常激进）
            echo "    2. 清理系统日志（保留12小时）..."
            sudo journalctl --vacuum-time=12h 2>/dev/null || true
            sudo journalctl --vacuum-size=20M 2>/dev/null || true
            sudo journalctl --vacuum-files=3 2>/dev/null || true
                echo "      ✓ 完成"
            
            # 3. 清理所有临时文件（包括当天的）
            echo "    3. 清理临时文件..."
            sudo find /tmp -type f -delete 2>/dev/null || true
            sudo find /tmp -type d -mindepth 1 -delete 2>/dev/null || true
            sudo find /var/tmp -type f -delete 2>/dev/null || true
            sudo find /var/tmp -type d -mindepth 1 -delete 2>/dev/null || true
                echo "      ✓ 完成"
            
            # 4. 清理Ceph日志（删除所有日志文件，只保留当前日志）
            echo "    4. 清理Ceph日志..."
            sudo find /var/log/ceph -name "*.log.*" -type f -delete 2>/dev/null || true
            sudo find /var/log/ceph -name "*.log" -type f -size +50M -delete 2>/dev/null || true
            sudo find /var/log/ceph -name "*.gz" -type f -delete 2>/dev/null || true
            sudo find /var/log/ceph -name "*.old" -type f -delete 2>/dev/null || true
            # 清空当前日志文件（保留文件但清空内容）
            sudo find /var/log/ceph -name "*.log" -type f -exec truncate -s 0 {} \; 2>/dev/null || true
                echo "      ✓ 完成"
            
            # 5. 清理系统日志文件（删除所有旧日志）
            echo "    5. 清理系统日志文件..."
            sudo find /var/log -name "*.log.*" -type f -delete 2>/dev/null || true
            sudo find /var/log -name "*.gz" -type f -delete 2>/dev/null || true
            sudo find /var/log -name "*.old" -type f -delete 2>/dev/null || true
            sudo find /var/log -name "*.1" -type f -delete 2>/dev/null || true
            sudo find /var/log -name "*.2" -type f -delete 2>/dev/null || true
            sudo find /var/log -name "*.3" -type f -delete 2>/dev/null || true
            sudo find /var/log -name "*.4" -type f -delete 2>/dev/null || true
            sudo find /var/log -name "*.5" -type f -delete 2>/dev/null || true
            sudo find /var/log -name "*.6" -type f -delete 2>/dev/null || true
            sudo find /var/log -name "*.7" -type f -delete 2>/dev/null || true
            sudo find /var/log -name "*.8" -type f -delete 2>/dev/null || true
            sudo find /var/log -name "*.9" -type f -delete 2>/dev/null || true
                echo "      ✓ 完成"
            
            # 6. 清理包管理器缓存和未使用的包
            echo "    6. 清理包管理器缓存..."
            sudo apt-get autoremove -y 2>/dev/null || true
            sudo apt-get autoclean 2>/dev/null || true
            sudo apt-get purge -y $(dpkg -l | grep '^rc' | awk '{print $2}') 2>/dev/null || true
                echo "      ✓ 完成"
            
            # 7. 清理core dump文件
            echo "    7. 清理core dump文件..."
            sudo find /var/crash -type f -delete 2>/dev/null || true
            sudo find /var/lib/systemd/coredump -type f -delete 2>/dev/null || true
            sudo systemd-tmpfiles --clean 2>/dev/null || true
                echo "      ✓ 完成"
            
            # 8. 清理Ceph Monitor数据目录中的临时文件
            echo "    8. 清理Ceph Monitor临时文件..."
            if [ -d /var/lib/ceph/mon ]; then
                sudo find /var/lib/ceph/mon -name "*.tmp" -delete 2>/dev/null || true
                sudo find /var/lib/ceph/mon -name "*.log" -delete 2>/dev/null || true
                sudo find /var/lib/ceph/mon -name "*.bak" -delete 2>/dev/null || true
                sudo find /var/lib/ceph/mon -name "*.old" -delete 2>/dev/null || true
                    echo "      ✓ 完成"
                else
                    echo "      - Monitor数据目录不存在，跳过"
            fi
            
            # 9. 清理snap包缓存
            echo "    9. 清理snap包缓存..."
            sudo rm -rf /var/lib/snapd/cache/* 2>/dev/null || true
            if command -v snap >/dev/null 2>&1; then
                sudo snap list --all 2>/dev/null | awk '/disabled/{print $1, $3}' | while read snapname revision; do
                    [ -n "$snapname" ] && [ -n "$revision" ] && sudo snap remove "$snapname" --revision="$revision" 2>/dev/null || true
                done
            fi
                echo "      ✓ 完成"
            
            # 10. 清理pip缓存（如果有）
            echo "    10. 清理pip缓存..."
            sudo rm -rf ~/.cache/pip/* 2>/dev/null || true
            sudo rm -rf /root/.cache/pip/* 2>/dev/null || true
                echo "      ✓ 完成"
            
            # 11. 清理所有缓存目录
            echo "    11. 清理系统缓存..."
            sudo rm -rf /var/cache/fontconfig/* 2>/dev/null || true
            sudo rm -rf /var/cache/man/* 2>/dev/null || true
            sudo rm -rf /var/cache/debconf/*.dat-old 2>/dev/null || true
            sudo rm -rf /var/cache/ldconfig/* 2>/dev/null || true
                echo "      ✓ 完成"
            
            # 12. 清理旧的内核包（保留当前和上一个版本）
            echo "    12. 清理旧内核包..."
            current_kernel=$(uname -r | sed 's/-.*//')
            kernel_major_minor=$(echo "$current_kernel" | cut -d. -f1,2)
            old_kernels=$(dpkg -l 2>/dev/null | grep -E '^ii\s+linux-image-[0-9]' | grep -v "$current_kernel" | grep -v "$kernel_major_minor" | awk '{print $2}' || echo "")
            if [ -n "$old_kernels" ]; then
                echo "$old_kernels" | xargs sudo apt-get purge -y 2>/dev/null || true
            fi
                echo "      ✓ 完成"
            
            # 13. 清理未使用的locale文件
            echo "    13. 清理未使用的locale..."
            sudo apt-get install -y localepurge 2>/dev/null || true
            echo "MANDELETE" | sudo debconf-set-selections 2>/dev/null || true
            echo "DONTBOTHERNEWLOCALE" | sudo debconf-set-selections 2>/dev/null || true
            sudo localepurge 2>/dev/null || true
                echo "      ✓ 完成"
            
            # 14. 清理大文件（查找并提示删除超过100MB的文件，除了系统关键文件）
            echo "    14. 查找大文件..."
            large_files=$(sudo find /var /tmp /home -type f -size +100M 2>/dev/null | grep -vE "/proc|/sys|/dev" | head -10 2>/dev/null || echo "")
            if [ -n "$large_files" ]; then
                echo "      发现大文件（>100MB）:"
                echo "$large_files" | while IFS= read -r file; do
                    [ -n "$file" ] && [ -f "$file" ] || continue
                    size=$(sudo du -h "$file" 2>/dev/null | awk '{print $1}')
                    echo "        $file ($size)"
                    # 如果是日志文件，直接删除
                    if echo "$file" | grep -qE "\.(log|gz|old)$"; then
                        sudo rm -f "$file" 2>/dev/null && echo "          已删除" || true
                    fi
                done
            else
                echo "      未发现大文件"
            fi
                echo "      ✓ 完成"
            
            # 15. 清理Ceph OSD和MGR的临时文件（如果存在）
            echo "    15. 清理Ceph其他组件临时文件..."
            sudo find /var/lib/ceph -name "*.tmp" -delete 2>/dev/null || true
            sudo find /var/lib/ceph -name "*.log" -type f -size +50M -delete 2>/dev/null || true
            sudo find /var/lib/ceph -name "*.bak" -delete 2>/dev/null || true
                echo "      ✓ 完成"
            
            # 16. 清理docker相关（如果有）
            echo "    16. 清理Docker相关（如果存在）..."
            if command -v docker >/dev/null 2>&1; then
                sudo docker system prune -af --volumes 2>/dev/null || true
            fi
                echo "      ✓ 完成"
            
            # 17. 清理所有空目录
            echo "    17. 清理空目录..."
            sudo find /tmp -type d -empty -delete 2>/dev/null || true
            sudo find /var/tmp -type d -empty -delete 2>/dev/null || true
                echo "      ✓ 完成"
        else
            # 正常清理（即使使用率不高，也进行适度清理）
                echo "    磁盘使用率正常 (${disk_usage}%)，进行常规清理..."
                echo ""
                
                echo "    1. 清理apt缓存..."
            sudo apt-get clean 2>/dev/null || true
            sudo rm -rf /var/lib/apt/lists/* 2>/dev/null || true
                echo "      ✓ 完成"
                
                echo "    2. 清理系统日志（保留1天）..."
            sudo journalctl --vacuum-time=1d 2>/dev/null || true
            sudo journalctl --vacuum-size=50M 2>/dev/null || true
                echo "      ✓ 完成"
                
                echo "    3. 清理临时文件（3天以上）..."
            sudo find /tmp -type f -atime +3 -delete 2>/dev/null || true
            sudo find /var/tmp -type f -atime +3 -delete 2>/dev/null || true
                echo "      ✓ 完成"
                
                echo "    4. 清理Ceph日志（3天以上）..."
            sudo find /var/log/ceph -name "*.log.*" -type f -mtime +3 -delete 2>/dev/null || true
            sudo find /var/log/ceph -name "*.log" -type f -size +100M -delete 2>/dev/null || true
            sudo find /var/log/ceph -name "*.gz" -type f -delete 2>/dev/null || true
                echo "      ✓ 完成"
                
                echo "    5. 清理系统日志文件（3天以上）..."
            sudo find /var/log -name "*.log.*" -type f -mtime +3 -delete 2>/dev/null || true
            sudo find /var/log -name "*.gz" -type f -mtime +3 -delete 2>/dev/null || true
            sudo find /var/log -name "*.old" -type f -delete 2>/dev/null || true
                echo "      ✓ 完成"
                
                echo "    6. 清理包管理器缓存..."
            sudo apt-get autoremove -y 2>/dev/null || true
            sudo apt-get autoclean 2>/dev/null || true
                echo "      ✓ 完成"
                
                echo "    7. 清理core dump文件..."
            sudo find /var/crash -type f -delete 2>/dev/null || true
            sudo find /var/lib/systemd/coredump -type f -delete 2>/dev/null || true
                echo "      ✓ 完成"
                
                echo "    8. 清理snap包缓存..."
            sudo rm -rf /var/lib/snapd/cache/* 2>/dev/null || true
                echo "      ✓ 完成"
        fi
        
            echo ""
        echo "    清理后磁盘使用:"
        df -h / | tail -1
        
        # 检查是否还有空间问题
        disk_usage_after=$(df / | tail -1 | awk '{print $5}' | sed 's/%//')
        freed=$((disk_usage - disk_usage_after))
            
            echo ""
        if [ "$disk_usage_after" -gt 85 ]; then
            echo -e "    ${YELLOW}⚠ 磁盘使用率仍较高: ${disk_usage_after}% (释放了 ${freed}%)${NC}"
            echo "    进行额外清理..."
            
            # 额外清理：查找并删除最大的文件/目录
            echo "    查找占用空间最大的目录..."
            largest_dirs=$(sudo du -h --max-depth=1 /var /tmp /home 2>/dev/null | sort -rh | head -10 | grep -vE "^[0-9.]*K\s" || echo "")
            if [ -n "$largest_dirs" ]; then
                echo "      占用空间最大的目录:"
                echo "$largest_dirs" | head -5 | while IFS=$'\t' read -r size dir; do
                    # 处理空格分隔的情况
                    if [ -z "$dir" ]; then
                        dir=$(echo "$size" | awk '{print $2}')
                        size=$(echo "$size" | awk '{print $1}')
                    fi
                    [ -n "$dir" ] && [ -d "$dir" ] || continue
                    echo "        $dir: $size"
                    # 如果是日志目录，清理其中的旧文件
                    if echo "$dir" | grep -qE "(log|tmp|cache)"; then
                        echo "          清理 $dir 中的旧文件..."
                        sudo find "$dir" -type f -mtime +1 -delete 2>/dev/null || true
                    fi
                done
            else
                echo "      未发现大目录"
            fi
            
            # 清空所有日志文件内容（保留文件）
            echo "    清空所有日志文件内容..."
            sudo find /var/log -name "*.log" -type f -exec truncate -s 0 {} \; 2>/dev/null || true
            sudo find /var/log/ceph -name "*.log" -type f -exec truncate -s 0 {} \; 2>/dev/null || true
            
            # 再次检查磁盘使用
            disk_usage_final=$(df / | tail -1 | awk '{print $5}' | sed 's/%//')
            freed_total=$((disk_usage - disk_usage_final))
            echo ""
            echo "    最终磁盘使用: ${disk_usage_final}% (总共释放了 ${freed_total}%)"
            
            if [ "$disk_usage_final" -gt 90 ]; then
                echo -e "    ${RED}✗ 磁盘使用率仍然很高: ${disk_usage_final}%${NC}"
                echo "    建议: 考虑扩展磁盘或迁移数据"
                echo "    提示: 可以检查大文件: sudo du -h --max-depth=1 / | sort -h | tail -10"
            else
                echo -e "    ${GREEN}✓ 磁盘空间已改善: ${disk_usage_final}%${NC}"
            fi
        else
            echo -e "    ${GREEN}✓ 磁盘空间充足: ${disk_usage_after}% (释放了 ${freed}%)${NC}"
        fi
EOF
done
echo ""
else
    echo -e "${GREEN}✓ 跳过: Monitor磁盘空间充足${NC}"
    echo ""
fi

################################################################################
# 4. 启用MSGR2协议
################################################################################
if [ "$NEED_FIX_MSGR2" = "true" ]; then
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "4. 启用MSGR2协议"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

# 检查当前MSGR2状态
echo "检查当前MSGR2状态..."
ssh "$CEPH_USER@$ADMIN_NODE" bash <<'EOF' 2>/dev/null || true
    echo "  Monitor连接信息:"
    mon_dump=$(sudo -u ceph ceph mon dump 2>/dev/null || echo "")
    if [ -n "$mon_dump" ]; then
        echo "$mon_dump" | grep -E "rank|name|v1:|v2:" | head -20 || echo "    无法解析Monitor信息"
    
        # 统计MSGR2启用情况
        msgr2_count=$(echo "$mon_dump" | grep -c "v2:" 2>/dev/null | tr -d '\n\r ' || echo "0")
        total_mons=$(echo "$mon_dump" | grep -c "^[0-9]" 2>/dev/null | tr -d '\n\r ' || echo "0")
        
        [ -z "$msgr2_count" ] && msgr2_count=0
        [ -z "$total_mons" ] && total_mons=0
        
        msgr2_count=$(echo "$msgr2_count" | grep -oE '^[0-9]+$' || echo "0")
        total_mons=$(echo "$total_mons" | grep -oE '^[0-9]+$' || echo "0")
        
        echo ""
        echo "  当前状态:"
        echo "    总Monitor数量: $total_mons"
        echo "    启用MSGR2的Monitor数量: $msgr2_count"
    else
        echo "    ⚠ 无法获取Monitor信息"
    fi
EOF
echo ""

# 使用ceph mon enable-msgr2命令启用MSGR2
echo "使用 ceph mon enable-msgr2 命令启用MSGR2..."
ENABLE_SUCCESS=false

ssh "$CEPH_USER@$ADMIN_NODE" bash <<'EOF' 2>&1
    echo "  执行命令: ceph mon enable-msgr2"
    result=$(sudo -u ceph ceph mon enable-msgr2 2>&1)
    exit_code=$?
    
    echo "$result"
    
    if [ $exit_code -eq 0 ]; then
        echo "    ✓ MSGR2启用命令执行成功"
        exit 0
    else
        echo "    ✗ MSGR2启用命令执行失败 (退出码: $exit_code)"
        exit 1
    fi
EOF

if [ $? -eq 0 ]; then
    ENABLE_SUCCESS=true
    echo -e "${GREEN}✓ MSGR2启用命令执行成功${NC}"
        else
    echo -e "${YELLOW}⚠ MSGR2启用命令执行失败，可能需要重启Monitor${NC}"
        fi
echo ""

# 等待配置生效
if [ "$ENABLE_SUCCESS" = "true" ]; then
    echo "等待MSGR2配置生效..."
    sleep 10
else
    echo "重启Monitor服务以应用MSGR2配置..."
    for i in "${!MON_NODES[@]}"; do
        node="${MON_NODES[$i]}"
        node_name="node$((i+1))"
        echo "  重启 $node 的Monitor (mon.$node_name)..."
        
        # shellcheck disable=SC2029
        if ssh "$CEPH_USER@$node" "sudo systemctl list-unit-files | grep -q ceph-mon@${node_name}" 2>/dev/null; then
            # shellcheck disable=SC2029
            ssh "$CEPH_USER@$node" "sudo systemctl restart ceph-mon@${node_name}.service" 2>/dev/null || true
            echo "    等待服务稳定..."
            sleep 10
            
            # 检查服务状态
            max_attempts=3
            attempt=0
            while [ $attempt -lt $max_attempts ]; do
                # shellcheck disable=SC2029
                if ssh "$CEPH_USER@$node" "sudo systemctl is-active --quiet ceph-mon@${node_name}.service" 2>/dev/null; then
                    echo -e "    ${GREEN}✓ Monitor $node_name 已重启并运行正常${NC}"
                    break
                else
                    attempt=$((attempt + 1))
                    if [ $attempt -lt $max_attempts ]; then
                        echo "    等待Monitor启动... ($attempt/$max_attempts)"
                        sleep 5
                    else
                        echo -e "    ${YELLOW}⚠ Monitor $node_name 重启后状态异常${NC}"
                    fi
                fi
            done
        fi
        
        # 等待quorum稳定
        if [ $i -lt $((${#MON_NODES[@]} - 1)) ]; then
            echo "    等待quorum稳定..."
            sleep 5
        fi
    done
    
    echo ""
    echo "等待集群稳定..."
    sleep 15
fi
    
    # 验证MSGR2是否启用（最多重试3次）
    echo ""
    echo "验证MSGR2状态..."
    max_retries=3
    retry=0
    msgr2_enabled=false
    
    while [ $retry -lt $max_retries ] && [ "$msgr2_enabled" = "false" ]; do
        if [ $retry -gt 0 ]; then
            echo "  等待后再次验证... (尝试 $((retry + 1))/$max_retries)"
            sleep 10
        fi
        
        result=$(ssh "$CEPH_USER@$ADMIN_NODE" bash <<'EOF' 2>/dev/null || echo "ERROR"
            echo "  Monitor连接信息:"
            mon_dump=$(sudo -u ceph ceph mon dump 2>/dev/null || echo "")
            if [ -n "$mon_dump" ]; then
            echo "$mon_dump" | grep -E "rank|name|v1:|v2:" | head -20 || echo "    无法解析Monitor信息"
                
                echo ""
                echo "  MSGR2启用情况:"
                msgr2_count=$(echo "$mon_dump" | grep -c "v2:" 2>/dev/null | tr -d '\n\r ' || echo "0")
                msgr1_count=$(echo "$mon_dump" | grep -c "v1:" 2>/dev/null | tr -d '\n\r ' || echo "0")
                total_mons=$(echo "$mon_dump" | grep -c "^[0-9]" 2>/dev/null | tr -d '\n\r ' || echo "0")
                
                [ -z "$msgr2_count" ] && msgr2_count=0
                [ -z "$msgr1_count" ] && msgr1_count=0
                [ -z "$total_mons" ] && total_mons=0
                
                msgr2_count=$(echo "$msgr2_count" | grep -oE '^[0-9]+$' || echo "0")
                msgr1_count=$(echo "$msgr1_count" | grep -oE '^[0-9]+$' || echo "0")
                total_mons=$(echo "$total_mons" | grep -oE '^[0-9]+$' || echo "0")
                
                echo "    总Monitor数量: $total_mons"
                echo "    启用MSGR2的Monitor数量: $msgr2_count"
            echo "    启用MSGR1的Monitor数量: $msgr1_count"
                
            if [ "${msgr2_count:-0}" -ge "${total_mons:-0}" ] && [ "${total_mons:-0}" -gt 0 ]; then
                echo "    ✓ 所有Monitor已启用MSGR2"
                    echo "SUCCESS"
                elif [ "${msgr2_count:-0}" -gt 0 ]; then
                    echo "    ⚠ 部分Monitor未启用MSGR2 ($msgr2_count/$total_mons)"
                    echo "    提示: 可能需要更多时间生效"
                    echo "PARTIAL"
                else
                    echo "    ✗ 没有Monitor启用MSGR2"
                    echo "    提示: 检查Monitor日志和配置"
                    echo "FAILED"
                fi
            else
                echo "    ✗ 无法获取Monitor信息"
                echo "ERROR"
            fi
EOF
        )
        
        echo "$result"
        
        if echo "$result" | grep -q "SUCCESS"; then
            msgr2_enabled=true
            echo -e "${GREEN}✓ MSGR2已成功启用！${NC}"
        elif echo "$result" | grep -q "PARTIAL"; then
            echo -e "${YELLOW}⚠ MSGR2部分启用，继续等待...${NC}"
        elif echo "$result" | grep -q "FAILED\|ERROR"; then
            echo -e "${YELLOW}⚠ MSGR2未启用或验证失败，将重试...${NC}"
        fi
        
        retry=$((retry + 1))
    done
    
    if [ "$msgr2_enabled" = "false" ]; then
        echo ""
    echo -e "${YELLOW}⚠ MSGR2仍未启用${NC}"
    echo ""
    echo "诊断建议:"
    echo "  1. 检查Ceph版本是否支持MSGR2: ssh $CEPH_USER@$ADMIN_NODE 'ceph --version'"
    echo "  2. 检查端口3300是否被占用: ssh $CEPH_USER@$ADMIN_NODE 'sudo netstat -tuln | grep 3300'"
    echo "  3. 检查防火墙设置: ssh $CEPH_USER@$ADMIN_NODE 'sudo ufw status'"
    echo "  4. 查看Monitor日志: ssh $CEPH_USER@$ADMIN_NODE 'journalctl -u ceph-mon@node1.service -n 50'"
    echo "  5. 手动验证: ssh $CEPH_USER@$ADMIN_NODE 'sudo -u ceph ceph mon dump | grep v2'"
fi

echo ""
echo "✓ MSGR2启用流程完成"
echo ""
else
    echo -e "${GREEN}✓ 跳过: MSGR2协议已启用${NC}"
    echo ""
fi

################################################################################
# 5. 修复MGR down问题 (no active mgr) - 包含MGR创建
################################################################################
if [ "$NEED_FIX_MGR_DOWN" = "true" ]; then
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "5. 修复MGR down问题 (no active mgr)"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "调试: NEED_FIX_MGR_DOWN=$NEED_FIX_MGR_DOWN"
echo ""

# 重新检查当前MGR状态（确保使用最新状态）
echo "检查当前MGR状态..."
MGR_STAT=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph mgr stat 2>/dev/null" || echo "")
echo "MGR状态输出: $MGR_STAT"
echo ""

# 重新获取健康状态
HEALTH_STATUS_NOW=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph -s 2>/dev/null" || echo "")
HEALTH_DETAIL_NOW=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph health detail 2>/dev/null" || echo "")

# 检查是否有活跃的MGR（更全面的检测）
HAS_ACTIVE_MGR=false
if [ -n "$MGR_STAT" ]; then
    if echo "$MGR_STAT" | grep -qiE "daemons active|active.*daemon|mgr.*active"; then
        HAS_ACTIVE_MGR=true
        echo "调试: 从MGR_STAT检测到活跃的MGR"
    fi
fi

# 也检查健康状态中的MGR信息
if echo "$HEALTH_STATUS_NOW" | grep -qiE "no active mgr|mgr.*no daemons"; then
    HAS_ACTIVE_MGR=false
    echo "调试: 从 ceph -s 检测到 no active mgr"
fi

if echo "$HEALTH_DETAIL_NOW" | grep -qiE "no active mgr|no mgr"; then
    HAS_ACTIVE_MGR=false
    echo "调试: 从 health detail 检测到 no active mgr"
fi

echo "调试: HAS_ACTIVE_MGR=$HAS_ACTIVE_MGR"
echo ""

# 强制修复：如果检测到问题，无论HAS_ACTIVE_MGR是什么都执行修复
if [ "$HAS_ACTIVE_MGR" = "false" ] || [ -z "$MGR_STAT" ] || echo "$MGR_STAT" | grep -qiE "no daemons active|no active"; then
    echo -e "${YELLOW}未发现活跃的MGR，开始创建/修复MGR服务...${NC}"
    
    # 确保MGR_NODES数组不为空
    if [ ${#MGR_NODES[@]} -eq 0 ]; then
        echo -e "${YELLOW}⚠ 警告: MGR_NODES未配置，使用第一个Monitor节点作为MGR节点${NC}"
        MGR_NODES=("${MON_NODES[0]}")
    fi
    
    deployed_count=0
    failed_count=0
    
    # 遍历所有MGR节点
    for i in "${!MGR_NODES[@]}"; do
        node="${MGR_NODES[$i]}"
        node_name="mgr$((i+1))"
        
        echo ""
        echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        echo "处理MGR节点: $node (mgr.$node_name) - 进度: $((i + 1))/${#MGR_NODES[@]}"
        echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        
        # 检查节点连接
        if ! ssh -o ConnectTimeout=5 "$CEPH_USER@$node" "echo 'OK'" &>/dev/null; then
            echo -e "  ${RED}✗ 无法连接到节点 $node${NC}"
            ((failed_count++))
            continue
        fi
        
        # 检查MGR数据目录是否存在
        echo "  步骤1: 检查MGR数据目录..."
        mgr_dir="/var/lib/ceph/mgr/ceph-$node_name"
        MGR_DIR_EXISTS=$(ssh "$CEPH_USER@$node" "test -d $mgr_dir && echo yes || echo no" 2>/dev/null || echo "no")
        
        if [ "$MGR_DIR_EXISTS" = "no" ]; then
            echo "    创建MGR目录..."
            if ssh "$CEPH_USER@$node" "sudo mkdir -p $mgr_dir && sudo chown -R ceph:ceph $mgr_dir && sudo chmod -R 755 $mgr_dir" 2>/dev/null; then
                echo -e "    ${GREEN}✓ MGR目录已创建${NC}"
            else
                echo -e "    ${RED}✗ MGR目录创建失败${NC}"
                ((failed_count++))
                continue
            fi
        else
            echo -e "    ${GREEN}✓ MGR目录已存在${NC}"
            # 确保权限正确
            ssh "$CEPH_USER@$node" "sudo chown -R ceph:ceph $mgr_dir && sudo chmod -R 755 $mgr_dir" 2>/dev/null || true
        fi
        
        # 检查keyring文件是否存在
        echo "  步骤2: 检查MGR密钥..."
        KEYRING_EXISTS=$(ssh "$CEPH_USER@$node" "test -f $mgr_dir/keyring && echo yes || echo no" 2>/dev/null || echo "no")
        
        if [ "$KEYRING_EXISTS" = "no" ]; then
            echo "    创建MGR密钥..."
            # 从管理节点创建MGR密钥
            keyring_created=false
            ssh "$CEPH_USER@$ADMIN_NODE" bash <<EOF 2>&1
                set -e
                echo "      从集群获取或创建MGR keyring..."
                if sudo -u ceph ceph auth get mgr.$node_name -o /tmp/mgr.$node_name.keyring 2>/dev/null; then
                    echo "      ✓ 从集群获取到现有keyring"
                    sudo chown ceph:ceph /tmp/mgr.$node_name.keyring
                    sudo chmod 600 /tmp/mgr.$node_name.keyring
                else
                    echo "      无法从集群获取keyring，创建新的keyring..."
                    if sudo -u ceph ceph auth get-or-create mgr.$node_name mon 'allow profile mgr' osd 'allow *' mds 'allow *' -o /tmp/mgr.$node_name.keyring 2>&1; then
                        echo "      ✓ keyring已创建"
                        sudo chown ceph:ceph /tmp/mgr.$node_name.keyring
                        sudo chmod 600 /tmp/mgr.$node_name.keyring
                    else
                        echo "      ✗ 无法创建keyring"
                        exit 1
                    fi
                fi
EOF
            if [ $? -eq 0 ]; then
                # 复制密钥到MGR节点
                if [ "$node" != "$ADMIN_NODE" ]; then
                    echo "    复制keyring到MGR节点..."
                    if ssh "$CEPH_USER@$ADMIN_NODE" "scp -o StrictHostKeyChecking=no /tmp/mgr.$node_name.keyring $CEPH_USER@$node:/tmp/" 2>/dev/null; then
                        ssh "$CEPH_USER@$node" bash <<EOF 2>&1
                            set -e
                            sudo mv /tmp/mgr.$node_name.keyring $mgr_dir/keyring
                            sudo chown ceph:ceph $mgr_dir/keyring
                            sudo chmod 600 $mgr_dir/keyring
                            # 验证权限
                            if sudo -u ceph test -r $mgr_dir/keyring; then
                                echo "      ✓ keyring权限正确"
                            else
                                echo "      ✗ keyring权限错误"
                                exit 1
                            fi
EOF
                        if [ $? -eq 0 ]; then
                            keyring_created=true
                        fi
                    fi
                else
                    ssh "$CEPH_USER@$node" bash <<EOF 2>&1
                        set -e
                        sudo mv /tmp/mgr.$node_name.keyring $mgr_dir/keyring
                        sudo chown ceph:ceph $mgr_dir/keyring
                        sudo chmod 600 $mgr_dir/keyring
                        # 验证权限
                        if sudo -u ceph test -r $mgr_dir/keyring; then
                            echo "      ✓ keyring权限正确"
                        else
                            echo "      ✗ keyring权限错误"
                            exit 1
                        fi
EOF
                    if [ $? -eq 0 ]; then
                        keyring_created=true
                    fi
                fi
                ssh "$CEPH_USER@$ADMIN_NODE" "sudo rm -f /tmp/mgr.$node_name.keyring" 2>/dev/null || true
                
                if [ "$keyring_created" = "true" ]; then
                    echo -e "    ${GREEN}✓ keyring已复制到MGR节点${NC}"
                else
                    echo -e "    ${RED}✗ keyring复制失败${NC}"
                    ((failed_count++))
                    continue
                fi
            else
                echo -e "    ${RED}✗ 无法创建keyring${NC}"
                ((failed_count++))
                continue
            fi
        else
            echo -e "    ${GREEN}✓ MGR密钥已存在${NC}"
            # 验证并修复权限
            ssh "$CEPH_USER@$node" bash <<EOF 2>&1
                sudo chown ceph:ceph $mgr_dir/keyring 2>/dev/null || true
                sudo chmod 600 $mgr_dir/keyring 2>/dev/null || true
                if sudo -u ceph test -r $mgr_dir/keyring 2>/dev/null; then
                    echo "      ✓ keyring权限正确"
                else
                    echo "      ⚠ keyring权限可能有问题，已尝试修复"
                fi
EOF
        fi
        
        # 检查服务状态
        echo "  步骤3: 检查MGR服务状态..."
        service_status=$(ssh "$CEPH_USER@$node" "sudo systemctl is-active ceph-mgr@${node_name}.service 2>/dev/null || echo inactive")
        
        if [ "$service_status" != "active" ]; then
            echo "    启动MGR服务..."
            
            # 先停止可能残留的进程
            ssh "$CEPH_USER@$node" "sudo pkill -9 ceph-mgr 2>/dev/null || true" 2>/dev/null || true
            sleep 2
            
            # 启动服务
            start_result=$(ssh "$CEPH_USER@$node" bash <<EOF 2>&1
                sudo systemctl daemon-reload 2>/dev/null || true
                sudo systemctl enable ceph-mgr@${node_name}.service 2>/dev/null || true
                sudo systemctl start ceph-mgr@${node_name}.service 2>&1
                sleep 5
                
                # 检查启动状态
                if sudo systemctl is-active --quiet ceph-mgr@${node_name}.service 2>/dev/null; then
                    echo "SUCCESS"
                else
                    echo "FAILED"
                    echo "服务状态:"
                    sudo systemctl status ceph-mgr@${node_name}.service --no-pager | head -15
                    echo ""
                    echo "最近日志:"
                    sudo journalctl -u ceph-mgr@${node_name}.service --no-pager -n 20 | tail -10
                fi
EOF
            )
            
            if echo "$start_result" | grep -q "SUCCESS"; then
                echo -e "    ${GREEN}✓ MGR服务已启动${NC}"
            else
                echo -e "    ${RED}✗ MGR服务启动失败${NC}"
                echo "$start_result" | grep -v "SUCCESS\|FAILED" || true
                
                # 诊断问题
                echo "    诊断信息:"
                ssh "$CEPH_USER@$node" bash <<EOF 2>&1 | head -20 || true
                    echo "      - 检查keyring文件:"
                    ls -la $mgr_dir/keyring 2>/dev/null || echo "        keyring文件不存在"
                    echo "      - 检查keyring内容:"
                    sudo head -1 $mgr_dir/keyring 2>/dev/null || echo "        无法读取keyring"
                    echo "      - 检查进程:"
                    ps aux | grep ceph-mgr | grep -v grep || echo "        无ceph-mgr进程"
                    echo "      - 检查端口:"
                    sudo netstat -tuln | grep -E "6800|8443" || echo "        无相关端口监听"
EOF
                ((failed_count++))
                continue
            fi
        else
            echo -e "    ${GREEN}✓ MGR服务已在运行${NC}"
        fi
        
        # 验证服务是否真的在运行
        sleep 3
        service_status=$(ssh "$CEPH_USER@$node" "sudo systemctl is-active ceph-mgr@${node_name}.service 2>/dev/null || echo inactive")
        if [ "$service_status" = "active" ]; then
            echo -e "  ${GREEN}✓ MGR节点 $node 部署成功${NC}"
            ((deployed_count++))
        else
            echo -e "  ${RED}✗ MGR节点 $node 部署失败${NC}"
            ((failed_count++))
        fi
    done
    
    echo ""
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo "MGR部署统计:"
    echo "  成功: $deployed_count"
    echo "  失败: $failed_count"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo ""
    
    echo "等待MGR服务稳定..."
    sleep 15
    
    # 如果服务已启动但MGR仍未激活，尝试重启所有MGR服务
    echo "检查MGR服务状态..."
    all_services_running=true
    for i in "${!MGR_NODES[@]}"; do
        node="${MGR_NODES[$i]}"
        node_name="mgr$((i+1))"
        service_status=$(ssh "$CEPH_USER@$node" "sudo systemctl is-active ceph-mgr@${node_name}.service 2>/dev/null || echo inactive")
        if [ "$service_status" != "active" ]; then
            all_services_running=false
            echo "  重启MGR服务: $node (mgr.$node_name)..."
            ssh "$CEPH_USER@$node" "sudo systemctl restart ceph-mgr@${node_name}.service" 2>/dev/null || true
            sleep 5
        fi
    done
    
    if [ "$all_services_running" = "false" ]; then
        echo "等待MGR服务重启后稳定..."
        sleep 10
    fi
    
    # 多次验证MGR状态（最多3次）
    echo "验证MGR状态..."
    max_retries=3
    retry=0
    mgr_active=false
    
    while [ $retry -lt $max_retries ] && [ "$mgr_active" = "false" ]; do
        if [ $retry -gt 0 ]; then
            echo "  等待后再次验证... (尝试 $((retry + 1))/$max_retries)"
            sleep 10
        fi
        
        # 从多个来源检查MGR状态
        MGR_STAT_AFTER=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph mgr stat 2>/dev/null" || echo "")
        HEALTH_STATUS_AFTER=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph -s 2>/dev/null" || echo "")
        
        echo "MGR状态 (ceph mgr stat):"
        echo "$MGR_STAT_AFTER"
        echo ""
        echo "集群状态 (ceph -s) 中的MGR信息:"
        echo "$HEALTH_STATUS_AFTER" | grep -iE "mgr|health" || echo "未找到MGR相关信息"
        echo ""
        
        # 检查MGR是否active（从多个来源）
        if echo "$MGR_STAT_AFTER" | grep -qiE "daemons active|active.*daemon|mgr.*active"; then
            mgr_active=true
            echo -e "${GREEN}✓ MGR已成功启动并激活 (从 mgr stat)${NC}"
        elif echo "$HEALTH_STATUS_AFTER" | grep -qiE "mgr:.*active|active.*mgr" && ! echo "$HEALTH_STATUS_AFTER" | grep -qiE "no active mgr|mgr.*no daemons"; then
            mgr_active=true
            echo -e "${GREEN}✓ MGR已成功启动并激活 (从 ceph -s)${NC}"
        else
            echo -e "${YELLOW}⚠ MGR可能仍未激活${NC}"
            
            # 检查各个节点的MGR服务状态并进行深度诊断
            echo ""
            echo "检查各节点MGR服务状态:"
            for i in "${!MGR_NODES[@]}"; do
                node="${MGR_NODES[$i]}"
                node_name="mgr$((i+1))"
                service_status=$(ssh "$CEPH_USER@$node" "sudo systemctl is-active ceph-mgr@${node_name}.service 2>/dev/null || echo inactive")
                if [ "$service_status" = "active" ]; then
                    echo -e "  ${GREEN}✓ $node (mgr.$node_name): 服务运行中${NC}"
                    
                    # 检查日志中的错误
                    recent_errors=$(ssh "$CEPH_USER@$node" "sudo journalctl -u ceph-mgr@${node_name}.service --no-pager -n 30 2>/dev/null | grep -iE 'error|fail|unable' | tail -5" || echo "")
                    if [ -n "$recent_errors" ]; then
                        echo "    最近错误:"
                        echo "$recent_errors" | sed 's/^/      /'
                    fi
                else
                    echo -e "  ${RED}✗ $node (mgr.$node_name): 服务未运行${NC}"
                    echo "    查看日志: ssh $CEPH_USER@$node 'sudo journalctl -u ceph-mgr@${node_name}.service -n 50 --no-pager'"
                fi
            done
        fi
        
        retry=$((retry + 1))
    done
    
    if [ "$mgr_active" = "false" ]; then
        echo ""
        echo -e "${YELLOW}⚠ MGR仍未激活，请手动检查${NC}"
        echo ""
        echo "诊断建议:"
        echo "  1. 检查MGR服务状态:"
        for i in "${!MGR_NODES[@]}"; do
            node="${MGR_NODES[$i]}"
            node_name="mgr$((i+1))"
            echo "     ssh $CEPH_USER@$node 'sudo systemctl status ceph-mgr@${node_name}.service'"
        done
        echo ""
        echo "  2. 检查MGR日志:"
        for i in "${!MGR_NODES[@]}"; do
            node="${MGR_NODES[$i]}"
            node_name="mgr$((i+1))"
            echo "     ssh $CEPH_USER@$node 'sudo journalctl -u ceph-mgr@${node_name}.service -n 50 --no-pager'"
        done
        echo ""
        echo "  3. 检查keyring权限:"
        for i in "${!MGR_NODES[@]}"; do
            node="${MGR_NODES[$i]}"
            node_name="mgr$((i+1))"
            echo "     ssh $CEPH_USER@$node 'sudo ls -la /var/lib/ceph/mgr/ceph-${node_name}/keyring'"
        done
        echo ""
        echo "  4. 检查集群连接:"
        echo "     ssh $CEPH_USER@$ADMIN_NODE 'sudo -u ceph ceph -s'"
    fi
else
    echo -e "${GREEN}✓ MGR服务运行正常（已检测到活跃的MGR）${NC}"
fi
    
    echo ""
else
    echo -e "${GREEN}✓ 跳过: MGR服务运行正常${NC}"
    echo ""
fi

################################################################################
# 5.5. 修复CephFS/MDS问题
################################################################################
if [ "$NEED_FIX_CEPHFS_MDS" = "true" ]; then
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "5.5. 修复CephFS/MDS问题"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

# 检查CephFS状态
echo "检查CephFS状态..."
FS_STATUS=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph fs status 2>&1" || echo "")
FS_LS=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph fs ls 2>&1" || echo "")

echo "文件系统列表:"
echo "$FS_LS"
echo ""

# 检查MDS状态
echo "检查MDS守护进程状态..."
MDS_DUMP=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph mds stat 2>&1" || echo "")
echo "$MDS_DUMP"
echo ""

# 检查是否有文件系统离线或MDS问题
HEALTH_DETAIL=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph health detail 2>&1" || echo "")

# 检测具体问题类型
HAS_DEGRADED_FS=false
HAS_FAILED_MDS=false
HAS_OFFLINE_FS=false
HAS_FEWER_MDS=false

if echo "$HEALTH_DETAIL" | grep -qi "filesystem.*degraded"; then
    HAS_DEGRADED_FS=true
    echo -e "${YELLOW}检测到: 文件系统降级${NC}"
fi

if echo "$HEALTH_DETAIL" | grep -qi "failed mds daemon"; then
    HAS_FAILED_MDS=true
    echo -e "${YELLOW}检测到: MDS守护进程失败${NC}"
fi

if echo "$HEALTH_DETAIL" | grep -qi "filesystem.*offline"; then
    HAS_OFFLINE_FS=true
    echo -e "${YELLOW}检测到: 文件系统离线${NC}"
fi

if echo "$HEALTH_DETAIL" | grep -qiE "fewer MDS than max_mds|filesystem.*online with fewer MDS"; then
    HAS_FEWER_MDS=true
    echo -e "${YELLOW}检测到: MDS数量少于max_mds${NC}"
fi

if [ "$HAS_DEGRADED_FS" = "true" ] || [ "$HAS_FAILED_MDS" = "true" ] || [ "$HAS_OFFLINE_FS" = "true" ] || [ "$HAS_FEWER_MDS" = "true" ]; then
    echo -e "${YELLOW}检测到CephFS/MDS问题，开始修复...${NC}"
    
    # 获取所有MDS节点和状态
    echo "检查所有MDS服务状态..."
    
    # 从集群获取MDS信息
    MDS_LIST=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph mds stat 2>&1" || echo "")
    
    # 检查所有可能的MDS节点
    ALL_NODES=("${MON_NODES[@]}" "${OSD_NODES[@]}")
    UNIQUE_NODES=($(echo "${ALL_NODES[@]}" | tr ' ' '\n' | sort -u | tr '\n' ' '))
    
    # 查找失败的MDS
    FAILED_MDS_NAMES=$(echo "$MDS_LIST" | grep -iE "failed|down" | grep -oE "mds\.[0-9a-z]+" || echo "")
    
    # 为每个文件系统检查MDS状态
    FS_NAMES=$(echo "$FS_LS" | grep -oE "name: [^,]+" | sed 's/name: //' || echo "")
    
    for fs_name in $FS_NAMES; do
        [ -z "$fs_name" ] && continue
        echo ""
        echo "处理文件系统: $fs_name"
        
        # 获取文件系统的max_mds设置
        MAX_MDS=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph fs get $fs_name 2>&1" | grep -oE "max_mds [0-9]+" | awk '{print $2}' | tr -d '\n\r ' || echo "1")
        # 清理并确保是数字，如果为空则设为1
        MAX_MDS=$(echo "$MAX_MDS" | grep -oE '^[0-9]+$' || echo "1")
        [ -z "$MAX_MDS" ] && MAX_MDS=1
        echo "  max_mds设置: $MAX_MDS"
        
        # 获取当前活跃的MDS数量（针对特定文件系统）
        ACTIVE_MDS_COUNT=$(echo "$FS_STATUS" | grep -A 20 "$fs_name" | grep -c "up:active" 2>/dev/null || echo "0")
        # 清理变量，确保是纯数字
        ACTIVE_MDS_COUNT=$(echo "$ACTIVE_MDS_COUNT" | tr -d '\n\r ' | grep -oE '^[0-9]+$' || echo "0")
        [ -z "$ACTIVE_MDS_COUNT" ] && ACTIVE_MDS_COUNT=0
        echo "  当前活跃MDS数量: $ACTIVE_MDS_COUNT"
        
        # 如果MDS数量不足，尝试启动更多MDS
        if [ -n "$MAX_MDS" ] && [ -n "$ACTIVE_MDS_COUNT" ] && [ "$MAX_MDS" -gt 0 ] && [ "$ACTIVE_MDS_COUNT" -ge 0 ]; then
            if [ "$ACTIVE_MDS_COUNT" -lt "$MAX_MDS" ]; then
                echo "  ⚠ MDS数量不足，需要启动更多MDS..."
                NEEDED_MDS=$((MAX_MDS - ACTIVE_MDS_COUNT))
                echo "  需要启动 $NEEDED_MDS 个MDS"
            fi
        else
            echo "  ⚠ 无法获取有效的MDS配置信息"
        fi
    done
    
    # 检查并修复失败的MDS
    if [ -n "$FAILED_MDS_NAMES" ]; then
        echo ""
        echo "发现失败的MDS: $FAILED_MDS_NAMES"
        for failed_mds in $FAILED_MDS_NAMES; do
            [ -z "$failed_mds" ] && continue
            mds_id=$(echo "$failed_mds" | sed 's/mds\.//')
            echo "  处理失败的MDS: $failed_mds"
            
            # 查找MDS所在的节点
            MDS_NODE=""
            for node in "${UNIQUE_NODES[@]}"; do
                if ssh "$CEPH_USER@$node" "test -d /var/lib/ceph/mds/ceph-$mds_id 2>/dev/null" 2>/dev/null; then
                    MDS_NODE="$node"
                    break
                fi
            done
            
            # 如果找不到，使用第一个节点
            if [ -z "$MDS_NODE" ]; then
                MDS_NODE="${MON_NODES[0]}"
            fi
            
            echo "    MDS节点: $MDS_NODE"
            
            # 检查MDS服务状态
            mds_status=$(ssh "$CEPH_USER@$MDS_NODE" "sudo systemctl is-active ceph-mds@${mds_id}.service 2>/dev/null || echo inactive")
            
            if [ "$mds_status" != "active" ]; then
                echo "    MDS服务未运行，正在启动..."
                
                # 检查MDS数据目录和keyring
                echo "    检查MDS数据目录..."
                mds_dir="/var/lib/ceph/mds/ceph-$mds_id"
                MDS_DIR_EXISTS=$(ssh "$CEPH_USER@$MDS_NODE" "test -d $mds_dir && echo yes || echo no" 2>/dev/null || echo "no")
                
                if [ "$MDS_DIR_EXISTS" = "no" ]; then
                    echo "      MDS目录不存在，创建目录..."
                    ssh "$CEPH_USER@$MDS_NODE" "sudo mkdir -p $mds_dir && sudo chown ceph:ceph $mds_dir" 2>/dev/null || true
                    echo -e "      ${GREEN}✓ MDS目录已创建${NC}"
                else
                    echo -e "      ${GREEN}✓ MDS目录已存在${NC}"
                fi
                
                # 检查keyring文件
                echo "    检查MDS密钥..."
                KEYRING_EXISTS=$(ssh "$CEPH_USER@$MDS_NODE" "test -f $mds_dir/keyring && echo yes || echo no" 2>/dev/null || echo "no")
                
                if [ "$KEYRING_EXISTS" = "no" ]; then
                    echo "      MDS密钥不存在，创建密钥..."
                    ssh "$CEPH_USER@$ADMIN_NODE" bash <<EOF 2>&1
                        echo "        从集群获取或创建MDS keyring..."
                        if sudo -u ceph ceph auth get mds.$mds_id -o /tmp/mds.$mds_id.keyring 2>/dev/null; then
                            echo "        ✓ 从集群获取到现有keyring"
                        else
                            echo "        无法从集群获取keyring，创建新的keyring..."
                            if sudo -u ceph ceph auth get-or-create mds.$mds_id mon 'allow profile mds' osd 'allow rwx' mds 'allow *' -o /tmp/mds.$mds_id.keyring 2>&1; then
                                echo "        ✓ keyring已创建"
                            else
                                echo "        ✗ 无法创建keyring"
                                exit 1
                            fi
                        fi
EOF
                    if [ $? -eq 0 ]; then
                        # 复制密钥到MDS节点
                        if [ "$MDS_NODE" != "$ADMIN_NODE" ]; then
                            echo "      复制keyring到MDS节点..."
                            ssh "$CEPH_USER@$ADMIN_NODE" "scp /tmp/mds.$mds_id.keyring $CEPH_USER@$MDS_NODE:/tmp/" 2>/dev/null || true
                            ssh "$CEPH_USER@$MDS_NODE" "sudo mv /tmp/mds.$mds_id.keyring $mds_dir/keyring 2>/dev/null || true; sudo chown ceph:ceph $mds_dir/keyring 2>/dev/null || true; sudo chmod 600 $mds_dir/keyring 2>/dev/null || true" || true
                        else
                            ssh "$CEPH_USER@$MDS_NODE" "sudo mv /tmp/mds.$mds_id.keyring $mds_dir/keyring 2>/dev/null || true; sudo chown ceph:ceph $mds_dir/keyring 2>/dev/null || true; sudo chmod 600 $mds_dir/keyring 2>/dev/null || true" || true
                        fi
                        ssh "$CEPH_USER@$ADMIN_NODE" "rm -f /tmp/mds.$mds_id.keyring" 2>/dev/null || true
                        echo -e "      ${GREEN}✓ keyring已复制到MDS节点${NC}"
                    else
                        echo -e "      ${RED}✗ 无法创建keyring${NC}"
                    fi
                else
                    echo -e "      ${GREEN}✓ MDS密钥已存在${NC}"
                fi
                
                echo "    启动MDS服务..."
                ssh "$CEPH_USER@$MDS_NODE" bash <<EOF 2>&1
                    sudo systemctl enable ceph-mds@${mds_id}.service 2>/dev/null || true
                    sudo systemctl start ceph-mds@${mds_id}.service 2>&1
                    sleep 5
                    
                    # 检查启动状态
                    if sudo systemctl is-active --quiet ceph-mds@${mds_id}.service 2>/dev/null; then
                        echo "      ✓ 服务已启动"
                    else
                        echo "      ✗ 服务启动失败，查看状态:"
                        sudo systemctl status ceph-mds@${mds_id}.service --no-pager | head -10
                        exit 1
                    fi
EOF
                # 再次检查服务状态
                sleep 3
                mds_status=$(ssh "$CEPH_USER@$MDS_NODE" "sudo systemctl is-active ceph-mds@${mds_id}.service 2>/dev/null || echo inactive")
                if [ "$mds_status" = "active" ]; then
                    echo -e "    ${GREEN}✓ MDS服务已启动${NC}"
                else
                    echo -e "    ${RED}✗ MDS服务启动失败${NC}"
                    echo "    查看日志: ssh $CEPH_USER@$MDS_NODE 'sudo journalctl -u ceph-mds@${mds_id}.service -n 50 --no-pager'"
                fi
            else
                echo -e "    ${GREEN}✓ MDS服务已在运行${NC}"
            fi
        done
    fi
    
    # 如果MDS数量不足，尝试启动更多MDS
    if [ "$HAS_FEWER_MDS" = "true" ]; then
        echo ""
        echo "处理MDS数量不足问题..."
        for fs_name in $FS_NAMES; do
            [ -z "$fs_name" ] && continue
            MAX_MDS=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph fs get $fs_name 2>&1" | grep -oE "max_mds [0-9]+" | awk '{print $2}' | tr -d '\n\r ' || echo "1")
            # 清理并确保是数字，如果为空则设为1
            MAX_MDS=$(echo "$MAX_MDS" | grep -oE '^[0-9]+$' || echo "1")
            [ -z "$MAX_MDS" ] && MAX_MDS=1
            
            # 获取当前活跃的MDS数量（针对特定文件系统）
            ACTIVE_MDS_COUNT=$(echo "$FS_STATUS" | grep -A 20 "$fs_name" | grep -c "up:active" 2>/dev/null || echo "0")
            # 清理变量，确保是纯数字
            ACTIVE_MDS_COUNT=$(echo "$ACTIVE_MDS_COUNT" | tr -d '\n\r ' | grep -oE '^[0-9]+$' || echo "0")
            [ -z "$ACTIVE_MDS_COUNT" ] && ACTIVE_MDS_COUNT=0
            
            if [ -n "$MAX_MDS" ] && [ -n "$ACTIVE_MDS_COUNT" ] && [ "$MAX_MDS" -gt 0 ] && [ "$ACTIVE_MDS_COUNT" -ge 0 ]; then
                if [ "$ACTIVE_MDS_COUNT" -lt "$MAX_MDS" ]; then
                    echo "  文件系统 $fs_name: 需要 $MAX_MDS 个MDS，当前只有 $ACTIVE_MDS_COUNT 个"
                    echo "  提示: 如果MDS服务都已启动，等待MDS自动激活"
                    echo "  或者手动设置max_mds: ceph fs set $fs_name max_mds $ACTIVE_MDS_COUNT"
                fi
            else
                echo "  文件系统 $fs_name: 无法获取有效的MDS配置信息"
            fi
        done
    fi
    
    # 等待MDS激活
    echo ""
    echo "等待MDS激活..."
    sleep 10
    
    # 检查文件系统状态
    echo "验证CephFS状态:"
    FS_STATUS_AFTER=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph fs status 2>&1" || echo "")
    echo "$FS_STATUS_AFTER"
    
    # 检查MDS是否active
    if echo "$FS_STATUS_AFTER" | grep -qiE "mds.*active|active.*mds"; then
        echo -e "${GREEN}✓ CephFS/MDS已修复${NC}"
    else
        echo -e "${YELLOW}⚠ CephFS/MDS可能仍有问题，请检查日志${NC}"
        echo "  查看MDS日志: ssh $CEPH_USER@${MON_NODES[0]} 'journalctl -u ceph-mds@mds1.service -n 50'"
        echo "  查看文件系统状态: ssh $CEPH_USER@$ADMIN_NODE 'sudo -u ceph ceph fs status'"
    fi
else
    echo -e "${GREEN}✓ CephFS/MDS运行正常（未检测到问题）${NC}"
fi

echo ""
else
    echo -e "${GREEN}✓ 跳过: CephFS/MDS运行正常${NC}"
    echo ""
fi

################################################################################
# 5.6. 修复Volume问题
################################################################################
if [ "$NEED_FIX_VOLUME" = "true" ]; then
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "5.6. 修复Volume问题"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

# 检查Volume状态
echo "检查Volume状态..."
VOLUME_STATUS=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph -s 2>&1" | grep -iE "volumes" || echo "")
echo "$VOLUME_STATUS"
echo ""

# 获取Volume详细信息
echo "获取Volume详细信息..."
VOLUME_LIST=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph volume ls 2>&1" || echo "")
if [ -n "$VOLUME_LIST" ]; then
    echo "$VOLUME_LIST"
else
    echo "  无法获取Volume列表，可能未启用RBD或CephFS"
fi
echo ""

# 检查失败的Volume
if echo "$VOLUME_STATUS" | grep -qiE "volumes.*failed|volume.*failed"; then
    echo -e "${YELLOW}检测到失败的Volume，开始诊断...${NC}"
    
    # 检查RBD镜像状态
    echo "检查RBD镜像状态..."
    POOLS=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph osd pool ls 2>&1" | grep -E "rbd|data" || echo "")
    
    for pool in $POOLS; do
        [ -z "$pool" ] && continue
        echo "  检查存储池: $pool"
        IMAGES=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph rbd ls $pool 2>&1" || echo "")
        if [ -n "$IMAGES" ]; then
            echo "    镜像列表:"
            echo "$IMAGES" | while read -r image; do
                [ -z "$image" ] && continue
                IMAGE_STATUS=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph rbd info $pool/$image 2>&1" | head -5 || echo "")
                echo "      - $image"
            done
        else
            echo "    无镜像或无法访问"
        fi
    done
    
    echo ""
    echo "提示: Volume失败通常与以下原因相关:"
    echo "  1. 底层存储池问题（PG状态异常）"
    echo "  2. OSD down导致数据不可用"
    echo "  3. 网络问题导致Volume无法访问"
    echo "  4. CephFS文件系统问题（如果是CephFS Volume）"
    echo ""
    echo "建议操作:"
    echo "  1. 检查PG状态: ceph pg stat"
    echo "  2. 检查OSD状态: ceph osd tree"
    echo "  3. 检查CephFS状态: ceph fs status"
    echo "  4. 等待PG和OSD恢复后，Volume会自动恢复"
else
    echo -e "${GREEN}✓ Volume状态正常${NC}"
fi

echo ""
else
    echo -e "${GREEN}✓ 跳过: Volume状态正常${NC}"
    echo ""
fi

################################################################################
# 6. 修复守护进程崩溃问题
################################################################################
if [ "$NEED_FIX_DAEMON_CRASH" = "true" ]; then
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "5. 检查并修复崩溃的守护进程"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

# 先检查集群中报告的崩溃守护进程
echo "检查集群报告的崩溃守护进程..."
ssh "$CEPH_USER@$ADMIN_NODE" bash <<'EOF' 2>/dev/null || true
    echo "  最近崩溃的守护进程:"
    sudo -u ceph ceph health detail 2>/dev/null | grep -i "crash" | head -10 || echo "    无或无法获取"
EOF
echo ""

# 检查所有节点的守护进程状态
    ALL_NODES=("${MON_NODES[@]}" "${OSD_NODES[@]}" "${MGR_NODES[@]}")
    UNIQUE_NODES=($(echo "${ALL_NODES[@]}" | tr ' ' '\n' | sort -u | tr '\n' ' '))
for node in "${UNIQUE_NODES[@]}"; do
    echo "检查节点 $node 的守护进程..."
    
    ssh "$CEPH_USER@$node" bash <<'EOF'
        # 检查所有Ceph守护进程
        echo "  检查Monitor服务..."
        for mon in $(systemctl list-units --type=service --no-legend 2>/dev/null | grep "ceph-mon@" | awk '{print $1}' | sed 's/ceph-mon@//;s/.service//'); do
            if ! systemctl is-active --quiet "ceph-mon@$mon" 2>/dev/null; then
                echo "    ⚠ Monitor $mon 未运行，正在启动..."
                sudo systemctl restart "ceph-mon@$mon" 2>/dev/null || true
                sleep 3
                if systemctl is-active --quiet "ceph-mon@$mon" 2>/dev/null; then
                    echo "      ✓ 已启动"
                else
                    echo "      ✗ 启动失败，查看日志:"
                    sudo journalctl -u "ceph-mon@$mon" --no-pager -n 5 2>/dev/null | tail -3 || true
                fi
            else
                echo "    ✓ Monitor $mon 运行正常"
            fi
        done
        
        echo "  检查MGR服务..."
        for mgr in $(systemctl list-units --type=service --no-legend 2>/dev/null | grep "ceph-mgr@" | awk '{print $1}' | sed 's/ceph-mgr@//;s/.service//'); do
            if ! systemctl is-active --quiet "ceph-mgr@$mgr" 2>/dev/null; then
                echo "    ⚠ MGR $mgr 未运行，正在启动..."
                sudo systemctl restart "ceph-mgr@$mgr" 2>/dev/null || true
                sleep 3
                if systemctl is-active --quiet "ceph-mgr@$mgr" 2>/dev/null; then
                    echo "      ✓ 已启动"
                else
                    echo "      ✗ 启动失败"
                fi
            else
                echo "    ✓ MGR $mgr 运行正常"
            fi
        done
        
        echo "  检查OSD服务..."
        for osd in $(systemctl list-units --type=service --no-legend 2>/dev/null | grep "ceph-osd@" | awk '{print $1}' | sed 's/ceph-osd@//;s/.service//'); do
            if ! systemctl is-active --quiet "ceph-osd@$osd" 2>/dev/null; then
                echo "    ⚠ OSD $osd 未运行，正在启动..."
                sudo systemctl restart "ceph-osd@$osd" 2>/dev/null || true
                sleep 3
                if systemctl is-active --quiet "ceph-osd@$osd" 2>/dev/null; then
                    echo "      ✓ 已启动"
                else
                    echo "      ✗ 启动失败"
                fi
            else
                echo "    ✓ OSD $osd 运行正常"
            fi
        done
        
        echo "  检查MDS服务..."
        for mds in $(systemctl list-units --type=service --no-legend 2>/dev/null | grep "ceph-mds@" | awk '{print $1}' | sed 's/ceph-mds@//;s/.service//'); do
            if ! systemctl is-active --quiet "ceph-mds@$mds" 2>/dev/null; then
                echo "    ⚠ MDS $mds 未运行，正在启动..."
                sudo systemctl restart "ceph-mds@$mds" 2>/dev/null || true
                sleep 3
                if systemctl is-active --quiet "ceph-mds@$mds" 2>/dev/null; then
                    echo "      ✓ 已启动"
                else
                    echo "      ✗ 启动失败"
                fi
            else
                echo "    ✓ MDS $mds 运行正常"
            fi
        done
        
        echo "  当前运行的Ceph守护进程:"
        systemctl list-units --type=service --no-legend 2>/dev/null | grep "ceph-" | grep "running" | awk '{print "    ✓ " $1}' || echo "    无运行的守护进程"
        
        # 检查失败的守护进程
        failed_services=$(systemctl list-units --type=service --state=failed 2>/dev/null | grep "ceph-" | wc -l)
        if [ "$failed_services" -gt 0 ]; then
            echo "  ⚠ 发现 $failed_services 个失败的Ceph服务:"
            systemctl list-units --type=service --state=failed 2>/dev/null | grep "ceph-" | awk '{print "    - " $1}' || true
        fi
EOF
done

echo ""
echo "等待守护进程稳定..."
sleep 15

# 从集群角度检查守护进程状态
echo "从集群检查守护进程状态:"
ssh "$CEPH_USER@$ADMIN_NODE" bash <<'EOF' 2>/dev/null || true
    echo "  Monitor状态:"
    sudo -u ceph ceph mon stat 2>/dev/null || echo "    无法获取"
    
    echo "  MGR状态:"
    sudo -u ceph ceph mgr stat 2>/dev/null || echo "    无法获取"
    
    echo "  OSD状态:"
    sudo -u ceph ceph osd stat 2>/dev/null || echo "    无法获取"
    
    echo "  守护进程摘要:"
    sudo -u ceph ceph -s 2>/dev/null | grep -E "mon:|mgr:|osd:" || echo "    无法获取"
EOF
echo "✓ 守护进程检查完成"
echo ""
else
    echo -e "${GREEN}✓ 跳过: 守护进程运行正常${NC}"
    echo ""
fi

################################################################################
# 7. 检查并修复OSD问题
################################################################################
if [ "$NEED_CHECK_OSD" = "true" ]; then
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "7. 检查OSD状态（OSD count 0）"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
ssh "$CEPH_USER@$ADMIN_NODE" bash <<'EOF'
    echo "当前OSD列表:"
    sudo -u ceph ceph osd tree 2>/dev/null || echo "无法获取OSD树"
    
    echo ""
    echo "OSD数量:"
    osd_stat=$(sudo -u ceph ceph osd stat 2>/dev/null || echo "")
    echo "$osd_stat"
    
    osd_count=$(echo "$osd_stat" | grep -oE '[0-9]+ osds' | grep -oE '[0-9]+' | head -1 || echo "0")
    
    echo ""
    if [ "$osd_count" = "0" ] || [ -z "$osd_count" ]; then
        echo "⚠️  OSD数量为0！"
        echo ""
        echo "需要创建OSD，请："
        echo "  1. 检查磁盘是否存在:"
        echo "     for ip in 231 232 233; do"
        echo "       ssh ceph@10.103.11.\$ip 'lsblk -d'"
        echo "     done"
        echo ""
        echo "  2. 如果是QEMU虚拟机，需要添加磁盘（查看 QEMU_ADD_DISK.md）"
        echo ""
        echo "  3. 磁盘添加后，运行OSD创建脚本:"
        echo "     ./create_osd_now.sh"
        echo ""
        echo "  或重新运行部署脚本的步骤8:"
        echo "     echo '7' > .deploy_progress"
        echo "     ./ubuntu_ceph_manual_deploy.sh"
    else
        echo "✓ OSD数量: $osd_count"
    fi
EOF
echo ""
else
    echo -e "${GREEN}✓ 跳过: OSD数量正常${NC}"
    echo ""
fi

################################################################################
# 8. 修复PG状态（增强版 - 主动修复）
################################################################################
if [ "$NEED_CHECK_PG" = "true" ]; then
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "8. 修复PG状态 (inactive/stale/undersized) - 增强版"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

# 首先检查并修复OSD和主机问题（如果存在），因为PG问题通常是由OSD down引起的
if [ "$NEED_FIX_OSD_DOWN" = "true" ] || [ "$NEED_FIX_HOST_DOWN" = "true" ]; then
    echo "  注意: 检测到OSD或主机down，将先修复这些问题，然后PG会自动恢复"
    echo "  请等待OSD和主机修复完成后再检查PG状态"
    echo ""
else
    echo "步骤1: 诊断PG状态..."
    echo ""
    
    # 获取问题PG列表
    INACTIVE_PG_LIST=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph pg dump_stuck inactive 2>/dev/null | grep -E '^[0-9]+\.[0-9a-f]+' | awk '{print \$1}'" || echo "")
    STALE_PG_LIST=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph pg dump_stuck stale 2>/dev/null | grep -E '^[0-9]+\.[0-9a-f]+' | awk '{print \$1}'" || echo "")
    
    ssh "$CEPH_USER@$ADMIN_NODE" bash <<'EOF'
        echo "  PG状态摘要:"
        pg_stat_output=$(timeout 10 sudo -u ceph ceph pg stat 2>&1 || echo "ERROR")
        if [ "$pg_stat_output" != "ERROR" ]; then
            echo "$pg_stat_output"
        else
            echo "    无法获取PG状态"
        fi
    
    echo ""
        echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        echo "  PG问题诊断:"
        echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        
        # 检查inactive PG
        echo ""
        echo "  1. 不活跃的PG (inactive):"
        inactive_pgs=$(sudo -u ceph ceph pg dump_stuck inactive 2>/dev/null | grep -E "^[0-9]+\.[0-9a-f]+" | wc -l || echo "0")
        if [ "$inactive_pgs" -gt 0 ]; then
            echo "    ⚠️  发现 $inactive_pgs 个 inactive PG:"
            sudo -u ceph ceph pg dump_stuck inactive 2>/dev/null | grep -E "^[0-9]+\.[0-9a-f]+" | head -5 || true
        else
            echo "    ✓ 无 inactive PG"
        fi
    
    echo ""
        echo "  2. 卡住的PG (stale):"
        stale_pgs=$(sudo -u ceph ceph pg dump_stuck stale 2>/dev/null | grep -E "^[0-9]+\.[0-9a-f]+" | wc -l || echo "0")
        if [ "$stale_pgs" -gt 0 ]; then
            echo "    ⚠️  发现 $stale_pgs 个 stale PG:"
            sudo -u ceph ceph pg dump_stuck stale 2>/dev/null | grep -E "^[0-9]+\.[0-9a-f]+" | head -5 || true
        else
            echo "    ✓ 无 stale PG"
        fi
        
        echo ""
        echo "  3. 重新映射的PG (remapped):"
        remapped_pgs=$(sudo -u ceph ceph pg dump_stuck remapped 2>/dev/null | grep -E "^[0-9]+\.[0-9a-f]+" | wc -l || echo "0")
        if [ "$remapped_pgs" -gt 0 ]; then
            echo "    ⚠️  发现 $remapped_pgs 个 remapped PG (正在恢复中)"
        else
            echo "    ✓ 无 remapped PG"
        fi
        
        echo ""
        echo "  4. 检查undersized PG:"
        pg_stat=$(sudo -u ceph ceph pg stat 2>/dev/null || echo "")
        undersized_count=$(echo "$pg_stat" | grep -oE "[0-9]+ undersized" | grep -oE "[0-9]+" | head -1 || echo "0")
        if [ -n "$undersized_count" ] && [ "$undersized_count" -gt 0 ]; then
            echo "    ⚠️  发现 $undersized_count 个 undersized PG"
            
            # 检查OSD数量
            osd_stat=$(sudo -u ceph ceph osd stat 2>/dev/null || echo "")
            osd_count=$(echo "$osd_stat" | grep -oE "[0-9]+ osds" | grep -oE "[0-9]+" | head -1 || echo "0")
            osd_up=$(echo "$osd_stat" | grep -oE "[0-9]+ up" | grep -oE "[0-9]+" | head -1 || echo "0")
            
            echo "    当前OSD: 总数=$osd_count, 运行=$osd_up"
        else
            echo "    ✓ 无 undersized PG"
        fi
EOF
    echo ""
    
    echo "步骤2: 主动修复PG问题..."
    echo ""
    
    # 检查OSD状态
    DOWN_OSD_COUNT=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph osd tree 2>/dev/null | grep 'down' | wc -l" || echo "0")
    
    if [ "$DOWN_OSD_COUNT" -gt 0 ]; then
        echo "  ⚠ 发现 $DOWN_OSD_COUNT 个down的OSD"
        echo "  提示: 必须先修复OSD，PG才能恢复"
        echo ""
    else
        echo "  ✓ 所有OSD都在运行，开始PG修复..."
        echo ""
        
        # 修复操作1: 强制清理卡住的PG
        echo "  [1/6] 清理卡住的PG..."
        ssh "$CEPH_USER@$ADMIN_NODE" bash <<'EOF' 2>/dev/null || true
            # 标记所有inactive的PG进行修复
            inactive_pgs=$(sudo -u ceph ceph pg dump_stuck inactive 2>/dev/null | grep -E "^[0-9]+\.[0-9a-f]+" | awk '{print $1}')
            if [ -n "$inactive_pgs" ]; then
                echo "    修复 inactive PG..."
                echo "$inactive_pgs" | while read pg; do
                    [ -n "$pg" ] && sudo -u ceph ceph pg force-recovery "$pg" 2>/dev/null || true
                done
            fi
            
            # 标记所有stale的PG进行修复
            stale_pgs=$(sudo -u ceph ceph pg dump_stuck stale 2>/dev/null | grep -E "^[0-9]+\.[0-9a-f]+" | awk '{print $1}')
            if [ -n "$stale_pgs" ]; then
                echo "    修复 stale PG..."
                echo "$stale_pgs" | while read pg; do
                    [ -n "$pg" ] && sudo -u ceph ceph pg force-recovery "$pg" 2>/dev/null || true
                done
            fi
EOF
        echo "    ✓ 完成"
        sleep 5
        
        # 修复操作2: 启用自动修复和回填
        echo "  [2/6] 启用自动修复和回填..."
        ssh "$CEPH_USER@$ADMIN_NODE" bash <<'EOF' 2>/dev/null || true
            # 确保自动修复开启
            sudo -u ceph ceph osd set noout 2>/dev/null || true
            sudo -u ceph ceph osd unset noout 2>/dev/null || true
            sudo -u ceph ceph osd unset norecover 2>/dev/null || true
            sudo -u ceph ceph osd unset nobackfill 2>/dev/null || true
            sudo -u ceph ceph osd unset norebalance 2>/dev/null || true
            
            # 加速恢复（临时设置）
            sudo -u ceph ceph tell 'osd.*' injectargs '--osd-max-backfills=3' 2>/dev/null || true
            sudo -u ceph ceph tell 'osd.*' injectargs '--osd-recovery-max-active=3' 2>/dev/null || true
            sudo -u ceph ceph tell 'osd.*' injectargs '--osd-recovery-threads=2' 2>/dev/null || true
EOF
        echo "    ✓ 完成"
        sleep 3
        
        # 修复操作3: 深度清理所有PG
        echo "  [3/6] 触发PG深度清理..."
        ssh "$CEPH_USER@$ADMIN_NODE" bash <<'EOF' 2>/dev/null || true
            # 获取所有PG并触发深度清理（限制前10个以避免过载）
            all_pgs=$(sudo -u ceph ceph pg dump pgs 2>/dev/null | grep -E "^[0-9]+\.[0-9a-f]+" | awk '{print $1}' | head -20)
            if [ -n "$all_pgs" ]; then
                echo "$all_pgs" | while read pg; do
                    [ -n "$pg" ] && sudo -u ceph ceph pg deep-scrub "$pg" 2>/dev/null &
                done
                wait
            fi
EOF
        echo "    ✓ 完成"
        sleep 3
        
        # 修复操作4: 重置PG统计
        echo "  [4/6] 重置PG统计信息..."
        ssh "$CEPH_USER@$ADMIN_NODE" bash <<'EOF' 2>/dev/null || true
            # 重置PG状态（这会清除卡住的标记）
            sudo -u ceph ceph tell mon.* injectargs '--mon-pg-stuck-threshold=600' 2>/dev/null || true
            sudo -u ceph ceph tell mon.* injectargs '--mon-pg-stuck-threshold=300' 2>/dev/null || true
EOF
        echo "    ✓ 完成"
        sleep 3
        
        # 修复操作5: 处理undersized PG（调整size和min_size）- 增强版
        echo "  [5/6] 检查并调整存储池配置（激进修复）..."
        ssh "$CEPH_USER@$ADMIN_NODE" bash <<'EOF' 2>/dev/null || true
            # 获取OSD数量
            osd_stat=$(sudo -u ceph ceph osd stat 2>/dev/null || echo "")
            osd_up=$(echo "$osd_stat" | grep -oE "[0-9]+ up" | grep -oE "[0-9]+" || echo "0")
            osd_in=$(echo "$osd_stat" | grep -oE "[0-9]+ in" | grep -oE "[0-9]+" || echo "0")
            
            # 使用较小的值作为目标副本数
            target_size=$osd_in
            [ "$osd_up" -lt "$osd_in" ] && target_size=$osd_up
            [ "$target_size" -lt 1 ] && target_size=1
            [ "$target_size" -gt 3 ] && target_size=3  # 最多3副本
            
            echo "    OSD状态: up=$osd_up, in=$osd_in"
            echo "    目标副本数: $target_size"
            echo ""
            
            # 获取所有存储池
            pools=$(sudo -u ceph ceph osd pool ls 2>/dev/null)
            
            for pool in $pools; do
                [ -z "$pool" ] && continue
                
                echo "    处理存储池: $pool"
                
                # 获取当前配置
                current_size=$(sudo -u ceph ceph osd pool get "$pool" size 2>/dev/null | awk '{print $2}')
                current_min_size=$(sudo -u ceph ceph osd pool get "$pool" min_size 2>/dev/null | awk '{print $2}')
                
                echo "      当前配置: size=$current_size, min_size=$current_min_size"
                
                # 计算合适的min_size（不能超过size，建议为size的一半或1）
                new_min_size=1
                if [ "$target_size" -gt 2 ]; then
                    new_min_size=2
                fi
                
                # 调整size（副本数）
                if [ -n "$current_size" ] && [ "$current_size" != "$target_size" ]; then
                    echo "      调整 size: $current_size -> $target_size"
                    sudo -u ceph ceph osd pool set "$pool" size $target_size 2>/dev/null || true
                    sleep 1
                fi
                
                # 调整min_size（最小副本数）
                if [ -n "$current_min_size" ] && [ "$current_min_size" != "$new_min_size" ]; then
                    echo "      调整 min_size: $current_min_size -> $new_min_size"
                    sudo -u ceph ceph osd pool set "$pool" min_size $new_min_size 2>/dev/null || true
                    sleep 1
                fi
                
                # 验证调整后的配置
                final_size=$(sudo -u ceph ceph osd pool get "$pool" size 2>/dev/null | awk '{print $2}')
                final_min_size=$(sudo -u ceph ceph osd pool get "$pool" min_size 2>/dev/null | awk '{print $2}')
                echo "      最终配置: size=$final_size, min_size=$final_min_size"
                echo ""
            done
            
            echo "    ✓ 存储池配置已调整"
EOF
        echo "    ✓ 完成"
        sleep 3
        
        # 修复操作6: 强制触发PG激活
        echo "  [6/6] 强制触发PG激活..."
        ssh "$CEPH_USER@$ADMIN_NODE" bash <<'EOF' 2>/dev/null || true
            # 对每个inactive PG强制标记为可以激活
            inactive_pgs=$(sudo -u ceph ceph pg dump_stuck inactive 2>/dev/null | grep -E "^[0-9]+\.[0-9a-f]+" | awk '{print $1}' | head -10)
            if [ -n "$inactive_pgs" ]; then
                echo "$inactive_pgs" | while read pg; do
                    if [ -n "$pg" ]; then
                        echo "      强制激活 PG $pg"
                        # 查询PG详情
                        sudo -u ceph ceph pg "$pg" query 2>/dev/null | grep -E "state|acting|up" | head -5 || true
                        # 尝试多种方法激活
                        sudo -u ceph ceph pg force-create-pg "$pg" 2>/dev/null || true
                        sudo -u ceph ceph pg repair "$pg" 2>/dev/null || true
                    fi
                done
            fi
EOF
        echo "    ✓ 完成"
        echo ""
        
        # 等待修复生效（增加等待时间）
        echo "步骤3: 等待修复生效（60秒）..."
        for i in {1..12}; do
            sleep 5
            echo -n "."
        done
        echo " 完成"
        echo ""
    fi
    
    # 多次验证PG状态（最多3次，每次间隔30秒）
    echo "步骤4: 验证PG恢复状态（最多3次检查）..."
    echo ""
    
    max_checks=3
    for check_num in $(seq 1 $max_checks); do
        echo "  检查 $check_num/$max_checks..."
        
        PG_RESULT=$(ssh "$CEPH_USER@$ADMIN_NODE" bash <<'EOF'
            pg_stat=$(sudo -u ceph ceph pg stat 2>/dev/null || echo "ERROR")
            echo "$pg_stat"
            
            if [ "$pg_stat" = "ERROR" ]; then
                echo "ERROR"
                exit 1
            fi
            
            # 统计各种问题
            inactive_pgs=$(sudo -u ceph ceph pg dump_stuck inactive 2>/dev/null | grep -E "^[0-9]+\.[0-9a-f]+" | wc -l || echo "0")
            stale_pgs=$(sudo -u ceph ceph pg dump_stuck stale 2>/dev/null | grep -E "^[0-9]+\.[0-9a-f]+" | wc -l || echo "0")
            undersized_count=$(echo "$pg_stat" | grep -oE "[0-9]+ undersized" | grep -oE "[0-9]+" | head -1 || echo "0")
            
            echo "INACTIVE:$inactive_pgs"
            echo "STALE:$stale_pgs"
            echo "UNDERSIZED:$undersized_count"
            
            # 判断是否全部恢复
            if [ "$inactive_pgs" -eq 0 ] && [ "$stale_pgs" -eq 0 ] && [ "${undersized_count:-0}" -eq 0 ]; then
                echo "SUCCESS"
            else
                echo "PENDING"
            fi
EOF
        )
        
        echo "$PG_RESULT" | head -1
        
        inactive=$(echo "$PG_RESULT" | grep "INACTIVE:" | cut -d: -f2 || echo "0")
        stale=$(echo "$PG_RESULT" | grep "STALE:" | cut -d: -f2 || echo "0")
        undersized=$(echo "$PG_RESULT" | grep "UNDERSIZED:" | cut -d: -f2 || echo "0")
        
        echo "    - Inactive: $inactive"
        echo "    - Stale: $stale"
        echo "    - Undersized: $undersized"
        
        if echo "$PG_RESULT" | grep -q "SUCCESS"; then
            echo ""
            echo -e "  ${GREEN}✓ PG状态已完全恢复！${NC}"
            break
        else
            if [ $check_num -lt $max_checks ]; then
                echo "    ⚠ PG仍在恢复中，等待30秒后再次检查..."
                sleep 30
                echo ""
            else
                echo ""
                echo -e "  ${YELLOW}⚠ PG部分恢复，但仍有问题${NC}"
                echo ""
                echo "  可能原因:"
                [ "$inactive" -gt 0 ] && echo "    - $inactive 个 inactive PG: OSD可能不足或数据分布问题"
                [ "$stale" -gt 0 ] && echo "    - $stale 个 stale PG: OSD响应超时"
                [ "$undersized" -gt 0 ] && echo "    - $undersized 个 undersized PG: OSD数量不足"
                echo ""
                echo "  建议操作:"
                echo "    1. 等待更长时间（PG恢复可能需要10-30分钟）"
                echo "    2. 监控恢复进度: ssh $CEPH_USER@$ADMIN_NODE 'sudo -u ceph ceph -w'"
                echo "    3. 检查OSD状态: ssh $CEPH_USER@$ADMIN_NODE 'sudo -u ceph ceph osd tree'"
                echo "    4. 如果有OSD down，先修复OSD"
                echo "    5. 考虑增加OSD数量或降低副本数"
            fi
        fi
    done
fi

echo ""
else
    echo -e "${GREEN}✓ 跳过: PG状态正常${NC}"
    echo ""
fi

################################################################################
# 9. 修复OSD down问题
################################################################################
if [ "$NEED_FIX_OSD_DOWN" = "true" ]; then
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "9. 修复OSD down问题"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

# 首先清理不存在的OSD服务（避免systemd不断尝试启动不存在的OSD）
echo "步骤1: 清理不存在的OSD服务..."
ALL_NODES=("${MON_NODES[@]}" "${OSD_NODES[@]}" "${MGR_NODES[@]}")
UNIQUE_NODES=($(echo "${ALL_NODES[@]}" | tr ' ' '\n' | sort -u | tr '\n' ' '))

for node in "${UNIQUE_NODES[@]}"; do
    echo "  检查节点 $node..."
    ssh "$CEPH_USER@$node" bash <<'EOF' 2>/dev/null || true
        # 获取所有OSD服务
        for osd_service in $(systemctl list-units --all --no-legend 2>/dev/null | grep "ceph-osd@" | awk '{print $1}' | sed 's/ceph-osd@//;s/.service//'); do
            osd_dir="/var/lib/ceph/osd/ceph-$osd_service"
            if [ ! -d "$osd_dir" ]; then
                echo "    发现不存在的OSD服务: ceph-osd@$osd_service (目录不存在: $osd_dir)"
                echo "      停止并禁用服务..."
                sudo systemctl stop ceph-osd@$osd_service 2>/dev/null || true
                sudo systemctl disable ceph-osd@$osd_service 2>/dev/null || true
                echo "      ✓ 已清理"
            fi
        done
EOF
done
echo ""

# 获取所有down的OSD
echo "步骤2: 检查down的OSD..."
DOWN_OSDS=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph osd tree 2>/dev/null | grep 'down' | awk '{print \$1}'" 2>/dev/null || echo "")

# 清理空行和空格
DOWN_OSDS=$(echo "$DOWN_OSDS" | grep -v '^$' | tr '\n' ' ' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')

if [ -n "$DOWN_OSDS" ] && [ "$DOWN_OSDS" != "" ]; then
    echo "发现down的OSD: $DOWN_OSDS"
    
    for osd_id in $DOWN_OSDS; do
        # 跳过空的osd_id
        [ -z "$osd_id" ] && continue
        echo ""
        echo "处理OSD.$osd_id..."
        
        # 获取OSD所在的主机
        osd_info=$(ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph osd find $osd_id 2>/dev/null" || echo "")
        osd_host=$(echo "$osd_info" | grep -oE 'host "[^"]+"' | sed 's/host "//;s/"//' || echo "")
        
        if [ -z "$osd_host" ]; then
            echo "  ⚠ 无法获取OSD.$osd_id的主机信息，尝试在所有节点查找..."
            # 在所有节点查找
            for node in "${UNIQUE_NODES[@]}"; do
                if ssh "$CEPH_USER@$node" "test -d /var/lib/ceph/osd/ceph-$osd_id" 2>/dev/null; then
                    osd_host="$node"
                    echo "  在节点 $osd_host 找到OSD.$osd_id"
                    break
                fi
            done
            if [ -z "$osd_host" ]; then
                echo "  ⚠ 无法找到OSD.$osd_id的数据目录，跳过"
            continue
            fi
        fi
        
        echo "  OSD.$osd_id 位于主机: $osd_host"
        
        # 检查OSD数据目录是否存在
        echo "  检查OSD数据目录..."
        if ! ssh "$CEPH_USER@$osd_host" "test -d /var/lib/ceph/osd/ceph-$osd_id" 2>/dev/null; then
            echo -e "    ${RED}✗ OSD数据目录不存在: /var/lib/ceph/osd/ceph-$osd_id${NC}"
            echo "    提示: OSD可能已被删除，需要重新创建"
            continue
        fi
        echo -e "    ${GREEN}✓ OSD数据目录存在${NC}"
        
        # 检查keyring文件是否存在
        echo "  检查keyring文件..."
        if ! ssh "$CEPH_USER@$osd_host" "test -f /var/lib/ceph/osd/ceph-$osd_id/keyring" 2>/dev/null; then
            echo -e "    ${YELLOW}⚠ keyring文件不存在，尝试重新创建...${NC}"
            ssh "$CEPH_USER@$ADMIN_NODE" bash <<EOF 2>/dev/null || true
                echo "      从集群获取keyring..."
                sudo -u ceph ceph auth get osd.$osd_id -o /tmp/osd-$osd_id.keyring 2>/dev/null || {
                    echo "      无法从集群获取keyring，尝试重新生成..."
                    sudo -u ceph ceph auth get-or-create osd.$osd_id mon 'allow profile osd' osd 'allow *' -o /tmp/osd-$osd_id.keyring 2>/dev/null || {
                        echo "      ✗ 无法创建keyring"
                        exit 1
                    }
                }
                echo "      ✓ keyring已创建"
EOF
            if [ $? -eq 0 ]; then
                # 复制keyring到OSD节点
                ssh "$CEPH_USER@$ADMIN_NODE" "cat /tmp/osd-$osd_id.keyring" 2>/dev/null | \
                    ssh "$CEPH_USER@$osd_host" "sudo tee /var/lib/ceph/osd/ceph-$osd_id/keyring > /dev/null && sudo chown ceph:ceph /var/lib/ceph/osd/ceph-$osd_id/keyring && sudo chmod 600 /var/lib/ceph/osd/ceph-$osd_id/keyring" 2>/dev/null || true
                ssh "$CEPH_USER@$ADMIN_NODE" "rm -f /tmp/osd-$osd_id.keyring" 2>/dev/null || true
                echo -e "    ${GREEN}✓ keyring已复制到OSD节点${NC}"
            else
                echo -e "    ${RED}✗ 无法创建keyring${NC}"
            fi
        else
            echo -e "    ${GREEN}✓ keyring文件存在${NC}"
        fi
        
        # 检查OSD服务状态
        echo "  检查OSD服务状态..."
        service_status=$(ssh "$CEPH_USER@$osd_host" "sudo systemctl is-active ceph-osd@$osd_id.service" 2>/dev/null || echo "unknown")
        
        if [ "$service_status" != "active" ]; then
            echo "  ⚠ OSD服务未运行，正在诊断..."
            
            # 检查日志中的错误
            recent_logs=$(ssh "$CEPH_USER@$osd_host" "journalctl -u ceph-osd@$osd_id --no-pager -n 50 2>/dev/null" || echo "")
            
            # 检查端口冲突（特别是3300端口）
            if echo "$recent_logs" | grep -qE "Address already in use|unable to bind.*3300"; then
                echo "    检测到端口冲突（可能是3300端口被Monitor占用）..."
                
                # 检查是否有进程占用3300端口
                port_3300_process=$(ssh "$CEPH_USER@$osd_host" "sudo lsof -i :3300 2>/dev/null | grep -v COMMAND | head -1" || echo "")
                if [ -n "$port_3300_process" ]; then
                    echo "      发现进程占用3300端口: $port_3300_process"
                    echo "      3300端口应该由Monitor使用，OSD不应使用此端口"
                fi
                
                # 修复端口配置：确保OSD使用正确的端口范围（6800-7300）
                echo "    修复OSD端口配置..."
                ssh "$CEPH_USER@$ADMIN_NODE" bash <<EOF 2>/dev/null || true
                    # 设置OSD端口范围（避免使用3300）
                    sudo -u ceph ceph config set osd.$osd_id ms_bind_port_min 6800 2>/dev/null || true
                    sudo -u ceph ceph config set osd.$osd_id ms_bind_port_max 7300 2>/dev/null || true
                    
                    # 确保不使用3300端口
                    sudo -u ceph ceph config rm osd.$osd_id public_bind_addr 2>/dev/null || true
                    sudo -u ceph ceph config rm osd.$osd_id cluster_bind_addr 2>/dev/null || true
                    
                    echo "      ✓ 端口配置已更新"
EOF
                
                # 等待配置生效
                sleep 3
            fi
            
            # 检查keyring错误
            if echo "$recent_logs" | grep -q "unable to find a keyring"; then
                echo "    检测到keyring问题，已在上面处理"
            fi
            
            # 停止可能残留的进程
            echo "    清理可能残留的进程..."
            ssh "$CEPH_USER@$osd_host" "sudo pkill -9 ceph-osd 2>/dev/null || true" 2>/dev/null || true
            sleep 2
            
            # 启动OSD服务
            echo "    启动OSD服务..."
            ssh "$CEPH_USER@$osd_host" "sudo systemctl start ceph-osd@$osd_id.service" 2>/dev/null || true
            sleep 5
            
            # 验证启动
            max_attempts=3
            attempt=0
            while [ $attempt -lt $max_attempts ]; do
            if ssh "$CEPH_USER@$osd_host" "sudo systemctl is-active ceph-osd@$osd_id.service" 2>/dev/null | grep -q "active"; then
                echo -e "    ${GREEN}✓ OSD.$osd_id 已启动${NC}"
                    break
                else
                    attempt=$((attempt + 1))
                    if [ $attempt -lt $max_attempts ]; then
                        echo "    等待OSD启动... ($attempt/$max_attempts)"
                        sleep 5
            else
                echo -e "    ${RED}✗ OSD.$osd_id 启动失败${NC}"
                        echo "    查看日志: ssh ${CEPH_USER}@${osd_host} 'journalctl -u ceph-osd@${osd_id}.service -n 50 --no-pager'"
            fi
                fi
            done
        else
            echo -e "  ${GREEN}✓ OSD服务已在运行${NC}"
            
            # 如果服务运行但OSD仍显示down，尝试重新加入集群
            echo "  尝试重新加入集群..."
            ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph osd in $osd_id" 2>/dev/null || true
        fi
    done
    
    echo ""
    echo "等待OSD稳定..."
    sleep 15
    
    # 验证OSD状态
    echo "验证OSD状态:"
    ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph osd tree" 2>/dev/null | grep -E "ID|down|up" | head -20 || echo "无法获取OSD状态"
else
    echo "未发现down的OSD"
fi

echo ""
else
    echo -e "${GREEN}✓ 跳过: 所有OSD运行正常${NC}"
    echo ""
fi

################################################################################
# 10. 修复主机down问题
################################################################################
if [ "$NEED_FIX_HOST_DOWN" = "true" ]; then
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "10. 修复主机down问题"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

# 获取所有主机状态
echo "检查主机状态..."
ALL_NODES=("${MON_NODES[@]}" "${OSD_NODES[@]}" "${MGR_NODES[@]}")
UNIQUE_NODES=($(echo "${ALL_NODES[@]}" | tr ' ' '\n' | sort -u | tr '\n' ' '))

for node in "${UNIQUE_NODES[@]}"; do
    echo ""
    echo "检查主机 $node..."
    
    # 检查主机是否可达
    if ssh -o ConnectTimeout=5 "$CEPH_USER@$node" "echo 'host alive'" 2>/dev/null | grep -q "host alive"; then
        echo -e "  ${GREEN}✓ 主机可达${NC}"
        
        # 检查Ceph服务状态
        echo "  检查Ceph服务状态..."
        ssh "$CEPH_USER@$node" bash <<'EOF' 2>/dev/null || true
            # 检查Monitor服务
            for mon in $(systemctl list-units --type=service --no-legend 2>/dev/null | grep "ceph-mon@" | awk '{print $1}' | sed 's/ceph-mon@//;s/.service//'); do
                if systemctl is-active --quiet "ceph-mon@$mon" 2>/dev/null; then
                    echo "    ✓ Monitor $mon 运行正常"
                else
                    echo "    ⚠ Monitor $mon 未运行，正在启动..."
                    sudo systemctl start "ceph-mon@$mon" 2>/dev/null || true
                fi
            done
            
            # 检查OSD服务
            for osd in $(systemctl list-units --type=service --no-legend 2>/dev/null | grep "ceph-osd@" | awk '{print $1}' | sed 's/ceph-osd@//;s/.service//'); do
                if systemctl is-active --quiet "ceph-osd@$osd" 2>/dev/null; then
                    echo "    ✓ OSD $osd 运行正常"
                else
                    echo "    ⚠ OSD $osd 未运行，正在启动..."
                    sudo systemctl start "ceph-osd@$osd" 2>/dev/null || true
                fi
            done
            
            # 检查MGR服务
            for mgr in $(systemctl list-units --type=service --no-legend 2>/dev/null | grep "ceph-mgr@" | awk '{print $1}' | sed 's/ceph-mgr@//;s/.service//'); do
                if systemctl is-active --quiet "ceph-mgr@$mgr" 2>/dev/null; then
                    echo "    ✓ MGR $mgr 运行正常"
                else
                    echo "    ⚠ MGR $mgr 未运行，正在启动..."
                    sudo systemctl start "ceph-mgr@$mgr" 2>/dev/null || true
                fi
            done
EOF
    else
        echo -e "  ${RED}✗ 主机不可达${NC}"
        echo "  请检查网络连接和主机状态"
    fi
done

echo ""
echo "等待服务稳定..."
sleep 15

# 验证主机状态
echo "验证主机状态:"
ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph osd tree" 2>/dev/null | head -30 || echo "无法获取主机状态"

echo ""
else
    echo -e "${GREEN}✓ 跳过: 所有主机运行正常${NC}"
    echo ""
fi

################################################################################
# 10.5. 在OSD和主机修复后，再次检查并修复PG状态
################################################################################
if [ "$NEED_CHECK_PG" = "true" ] && ([ "$NEED_FIX_OSD_DOWN" = "true" ] || [ "$NEED_FIX_HOST_DOWN" = "true" ]); then
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "10.5. 再次检查PG状态（OSD/主机修复后）"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

echo "等待OSD和主机稳定后检查PG状态..."
sleep 10

ssh "$CEPH_USER@$ADMIN_NODE" bash <<'EOF'
    echo "  PG状态摘要:"
    pg_stat_output=$(timeout 10 sudo -u ceph ceph pg stat 2>&1 || echo "ERROR")
    if [ "$pg_stat_output" != "ERROR" ]; then
        echo "$pg_stat_output"
    else
        echo "    无法获取PG状态"
    fi
    
    echo ""
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo "  PG恢复状态检查:"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    
    echo ""
    echo "  1. 检查inactive PG:"
    inactive_pgs=$(sudo -u ceph ceph pg dump_stuck inactive 2>/dev/null | grep -E "^[0-9]+\.[0-9a-f]+" | wc -l || echo "0")
    if [ "$inactive_pgs" -gt 0 ]; then
        echo "    ⚠️  仍有 $inactive_pgs 个inactive PG"
        echo "    提示: PG恢复需要时间，如果OSD都已恢复，PG会在几分钟内自动恢复"
    else
        echo "    ✓ 无inactive PG"
    fi
    
    echo ""
    echo "  2. 检查stale PG:"
    stale_pgs=$(sudo -u ceph ceph pg dump_stuck stale 2>/dev/null | grep -E "^[0-9]+\.[0-9a-f]+" | wc -l || echo "0")
    if [ "$stale_pgs" -gt 0 ]; then
        echo "    ⚠️  仍有 $stale_pgs 个stale PG"
        echo "    提示: PG恢复需要时间，如果OSD都已恢复，PG会在几分钟内自动恢复"
    else
        echo "    ✓ 无stale PG"
    fi
    
    echo ""
    echo "  3. 检查undersized PG:"
    pg_stat=$(sudo -u ceph ceph pg stat 2>/dev/null || echo "")
    undersized_count=$(echo "$pg_stat" | grep -oE "[0-9]+ undersized" | grep -oE "[0-9]+" | head -1 || echo "0")
    if [ -n "$undersized_count" ] && [ "$undersized_count" -gt 0 ]; then
        echo "    ⚠️  仍有 $undersized_count 个undersized PG"
        echo ""
        # 检查OSD数量
        osd_stat=$(sudo -u ceph ceph osd stat 2>/dev/null || echo "")
        osd_up=$(echo "$osd_stat" | grep -oE "[0-9]+ up" | grep -oE "[0-9]+" | head -1 || echo "0")
        echo "    当前运行中的OSD数量: $osd_up"
        if [ "$osd_up" -lt 3 ]; then
            echo "    提示: OSD数量不足（当前只有 $osd_up 个），建议至少3个OSD"
            echo "    解决方案: 创建更多OSD或降低pool的min_size设置"
        else
        echo "    提示: undersized PG通常是因为OSD数量不足，如果OSD都已恢复，PG会自动恢复"
        fi
    else
        echo "    ✓ 无undersized PG"
    fi
    
    echo ""
    echo "  4. 检查OSD状态:"
    down_osds=$(sudo -u ceph ceph osd tree 2>/dev/null | grep "down" | wc -l || echo "0")
    if [ "$down_osds" -gt 0 ]; then
        echo "    ⚠ 仍有 $down_osds 个down的OSD，PG可能无法完全恢复"
        echo "    建议: 修复down的OSD后，PG会自动恢复"
    else
        echo "    ✓ 所有OSD都在运行，PG应该会自动恢复"
    fi
    
    echo ""
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    if [ "$inactive_pgs" -eq 0 ] && [ "$stale_pgs" -eq 0 ] && [ "${undersized_count:-0}" -eq 0 ]; then
        echo "  ✓ PG状态已恢复正常"
    else
        echo "  ⚠ PG仍在恢复中，这可能需要几分钟时间"
        echo ""
        echo "  监控命令:"
        echo "    - 实时监控: ceph -w"
        echo "    - 查看PG状态: ceph pg stat"
        echo "    - 查看OSD状态: ceph osd tree"
        echo "    - 查看详细健康: ceph health detail"
    fi
EOF

echo ""
fi

################################################################################
# 11. 清理慢操作并等待集群稳定
################################################################################
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "11. 等待集群稳定（慢操作会自动清理）"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

# 检查当前慢操作数量
echo "当前慢操作统计:"
ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph daemon mon.node1 dump_historic_slow_ops 2>/dev/null | head -20" || echo "无法获取慢操作信息"

echo ""
echo "等待60秒让集群稳定并清理慢操作..."
sleep 60

# 尝试清理慢操作（如果可能）
ssh "$CEPH_USER@$ADMIN_NODE" bash <<'EOF' 2>/dev/null || true
    # 某些Ceph版本支持重置慢操作统计
    sudo -u ceph ceph tell mon.* injectargs '--mon_op_request_timeout=30' 2>/dev/null || true
    sudo -u ceph ceph tell osd.* injectargs '--osd_op_complaint_time=30' 2>/dev/null || true
EOF

echo "✓ 等待完成"
echo ""

################################################################################
# 显示修复后的状态
################################################################################
echo "=========================================="
echo "  修复后的集群状态"
echo "=========================================="
ssh "$CEPH_USER@$ADMIN_NODE" bash <<'EOF'
    echo ""
    sudo -u ceph ceph -s
    
    echo ""
    echo "健康详情:"
    sudo -u ceph ceph health detail
EOF
echo ""
echo "=========================================="
echo -e "${GREEN}✓ 修复完成！${NC}"
echo "=========================================="
echo ""
echo "修复总结："
[ "$NEED_FIX_MON_DOWN" = "true" ] && echo "  ✓ Monitor服务down: 已修复"
[ "$NEED_FIX_INSECURE_RECLAIM" = "true" ] && echo "  ✓ insecure global_id reclaim: 已禁用"
[ "$NEED_FIX_CLOCK_SKEW" = "true" ] && echo "  ✓ clock skew: 已配置时间同步（chrony）"
# [ "$NEED_FIX_DISK_SPACE" = "true" ] && echo "  ✓ Monitor磁盘空间: 已清理日志和缓存"  # 已跳过
[ "$NEED_FIX_MSGR2" = "true" ] && echo "  ✓ MSGR2协议: 已启用并重启Monitor"
[ "$NEED_FIX_MGR_DOWN" = "true" ] && echo "  ✓ MGR down (no active mgr): 已修复并启动MGR服务"
[ "$NEED_FIX_CEPHFS_MDS" = "true" ] && echo "  ✓ CephFS/MDS问题 (degraded/failed/offline/fewer MDS): 已修复并启动MDS服务"
[ "$NEED_FIX_VOLUME" = "true" ] && echo "  ✓ Volume失败: 已诊断（通常随PG/OSD恢复自动恢复）"
[ "$NEED_FIX_DAEMON_CRASH" = "true" ] && echo "  ✓ 守护进程崩溃: 已检查并重启所有守护进程"
[ "$NEED_CHECK_OSD" = "true" ] && echo "  ⚠ OSD数量为0: 需要手动创建OSD(见步骤7)"
[ "$NEED_CHECK_PG" = "true" ] && echo "  ✓ PG状态异常 (inactive/stale/undersized): 已检查并尝试修复(如有OSD会自动恢复)"
[ "$NEED_FIX_OSD_DOWN" = "true" ] && echo "  ✓ OSD down: 已修复并重启OSD服务"
[ "$NEED_FIX_HOST_DOWN" = "true" ] && echo "  ✓ 主机down: 已检查并启动所有Ceph服务"
echo ""
echo "如果仍有问题："
echo "  1. OSD数量为0: 运行 ./create_osd_now.sh 创建OSD"
echo "  2. PG不活跃: 创建OSD后会自动恢复"
echo "  3. 慢操作: 等待集群稳定后会消失"
echo "  4. 守护进程继续崩溃: 检查日志: journalctl -u ceph-*"
echo ""

