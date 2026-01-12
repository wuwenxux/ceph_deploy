#!/bin/bash

################################################################################
# Ceph集群状态查询脚本
# 提供交互式菜单查看各种Ceph状态和日志
################################################################################

# 颜色定义
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
PURPLE='\033[0;35m'
CYAN='\033[0;36m'
NC='\033[0m'

# 加载配置
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ -f "$SCRIPT_DIR/config.sh" ]; then
    source "$SCRIPT_DIR/config.sh"
else
    echo -e "${RED}错误: 配置文件 config.sh 不存在！${NC}"
    exit 1
fi

ADMIN_NODE="${MON_NODES[0]}"

# 显示菜单
show_menu() {
    clear
    echo "=========================================="
    echo "  Ceph集群状态查询工具"
    echo "=========================================="
    echo ""
    echo "管理节点: $ADMIN_NODE"
    echo ""
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo "  请选择要查看的信息："
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo ""
    echo -e "  ${CYAN}1${NC}. 集群整体状态 (ceph -s)"
    echo -e "  ${CYAN}2${NC}. 集群健康详情 (ceph health detail)"
    echo -e "  ${CYAN}3${NC}. Monitor状态"
    echo -e "  ${CYAN}4${NC}. OSD状态"
    echo -e "  ${CYAN}5${NC}. MGR状态"
    echo -e "  ${CYAN}6${NC}. PG状态"
    echo -e "  ${CYAN}7${NC}. 存储池列表"
    echo -e "  ${CYAN}8${NC}. 存储使用情况 (ceph df)"
    echo -e "  ${CYAN}9${NC}. OSD树状图"
    echo -e "  ${CYAN}10${NC}. 服务状态 (所有节点)"
    echo -e "  ${CYAN}11${NC}. 最近的集群日志"
    echo -e "  ${CYAN}12${NC}. Monitor日志 (最近50行)"
    echo -e "  ${CYAN}13${NC}. OSD日志 (最近50行)"
    echo -e "  ${CYAN}14${NC}. MGR日志 (最近50行)"
    echo -e "  ${CYAN}15${NC}. 查看所有状态 (快速概览)"
    echo -e "  ${CYAN}0${NC}. 退出"
    echo ""
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo -n "请输入选项 [0-15]: "
}

# 显示集群整体状态
show_cluster_status() {
    echo ""
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo "集群整体状态"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph -s" 2>/dev/null || echo -e "${RED}无法获取集群状态${NC}"
    echo ""
    read -p "按Enter继续..."
}

# 显示健康详情
show_health_detail() {
    echo ""
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo "集群健康详情"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph health detail" 2>/dev/null || echo -e "${RED}无法获取健康详情${NC}"
    echo ""
    read -p "按Enter继续..."
}

# 显示Monitor状态
show_mon_status() {
    echo ""
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo "Monitor状态"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo ""
    echo "集群Monitor状态:"
    ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph mon stat" 2>/dev/null || echo -e "${RED}无法获取Monitor状态${NC}"
    echo ""
    echo "Monitor详细信息:"
    ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph mon dump" 2>/dev/null | head -30 || echo -e "${RED}无法获取Monitor详细信息${NC}"
    echo ""
    echo "各节点Monitor服务状态:"
    for i in "${!MON_NODES[@]}"; do
        node="${MON_NODES[$i]}"
        node_name="node$((i+1))"
        status=$(ssh "$CEPH_USER@$node" "sudo systemctl is-active ceph-mon@$node_name.service" 2>/dev/null || echo "unknown")
        if [ "$status" = "active" ]; then
            echo -e "  ${GREEN}✓${NC} $node (mon.$node_name): $status"
        else
            echo -e "  ${RED}✗${NC} $node (mon.$node_name): $status"
        fi
    done
    echo ""
    read -p "按Enter继续..."
}

# 显示OSD状态
show_osd_status() {
    echo ""
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo "OSD状态"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo ""
    echo "OSD统计:"
    ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph osd stat" 2>/dev/null || echo -e "${RED}无法获取OSD状态${NC}"
    echo ""
    echo "OSD树状图:"
    ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph osd tree" 2>/dev/null || echo -e "${RED}无法获取OSD树${NC}"
    echo ""
    echo "OSD详细信息:"
    ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph osd df" 2>/dev/null || echo -e "${RED}无法获取OSD详细信息${NC}"
    echo ""
    read -p "按Enter继续..."
}

# 显示MGR状态
show_mgr_status() {
    echo ""
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo "MGR状态"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo ""
    echo "MGR统计:"
    ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph mgr stat" 2>/dev/null || echo -e "${RED}无法获取MGR状态${NC}"
    echo ""
    echo "MGR服务:"
    ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph mgr services" 2>/dev/null || echo -e "${RED}无法获取MGR服务${NC}"
    echo ""
    echo "各节点MGR服务状态:"
    for i in "${!MGR_NODES[@]}"; do
        node="${MGR_NODES[$i]}"
        node_name="node$((i+1))"
        status=$(ssh "$CEPH_USER@$node" "sudo systemctl is-active ceph-mgr@$node_name.service" 2>/dev/null || echo "unknown")
        if [ "$status" = "active" ]; then
            echo -e "  ${GREEN}✓${NC} $node (mgr.$node_name): $status"
        else
            echo -e "  ${RED}✗${NC} $node (mgr.$node_name): $status"
        fi
    done
    echo ""
    read -p "按Enter继续..."
}

# 显示PG状态
show_pg_status() {
    echo ""
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo "PG状态"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo ""
    echo "PG统计:"
    ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph pg stat" 2>/dev/null || echo -e "${RED}无法获取PG状态${NC}"
    echo ""
    echo "不活跃的PG:"
    ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph pg dump_stuck inactive" 2>/dev/null | head -20 || echo "  无或无法获取"
    echo ""
    echo "卡住的PG:"
    ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph pg dump_stuck stale" 2>/dev/null | head -20 || echo "  无或无法获取"
    echo ""
    read -p "按Enter继续..."
}

# 显示存储池列表
show_pools() {
    echo ""
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo "存储池列表"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo ""
    ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph osd lspools" 2>/dev/null || echo -e "${RED}无法获取存储池列表${NC}"
    echo ""
    echo "存储池详细信息:"
    ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph df detail" 2>/dev/null | head -50 || echo -e "${RED}无法获取存储池详细信息${NC}"
    echo ""
    read -p "按Enter继续..."
}

# 显示存储使用情况
show_df() {
    echo ""
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo "存储使用情况"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo ""
    ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph df" 2>/dev/null || echo -e "${RED}无法获取存储使用情况${NC}"
    echo ""
    read -p "按Enter继续..."
}

# 显示OSD树状图
show_osd_tree() {
    echo ""
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo "OSD树状图"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo ""
    ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph osd tree" 2>/dev/null || echo -e "${RED}无法获取OSD树${NC}"
    echo ""
    read -p "按Enter继续..."
}

# 显示所有节点服务状态
show_service_status() {
    echo ""
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo "所有节点服务状态"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo ""
    
    ALL_NODES=("${MON_NODES[@]}" "${OSD_NODES[@]}" "${MGR_NODES[@]}")
    UNIQUE_NODES=($(echo "${ALL_NODES[@]}" | tr ' ' '\n' | sort -u | tr '\n' ' '))
    
    for node in "${UNIQUE_NODES[@]}"; do
        echo "节点: $node"
        echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        ssh "$CEPH_USER@$node" bash <<'EOF' 2>/dev/null || true
            echo "Monitor服务:"
            systemctl list-units --type=service --no-legend 2>/dev/null | grep "ceph-mon@" | awk '{printf "  %s: %s\n", $1, $3}' || echo "  无"
            
            echo "MGR服务:"
            systemctl list-units --type=service --no-legend 2>/dev/null | grep "ceph-mgr@" | awk '{printf "  %s: %s\n", $1, $3}' || echo "  无"
            
            echo "OSD服务:"
            systemctl list-units --type=service --no-legend 2>/dev/null | grep "ceph-osd@" | awk '{printf "  %s: %s\n", $1, $3}' || echo "  无"
            
            echo "MDS服务:"
            systemctl list-units --type=service --no-legend 2>/dev/null | grep "ceph-mds@" | awk '{printf "  %s: %s\n", $1, $3}' || echo "  无"
            
            echo "失败的服务:"
            systemctl list-units --type=service --state=failed 2>/dev/null | grep "ceph-" | awk '{printf "  %s: %s\n", $1, $3}' || echo "  无"
EOF
        echo ""
    done
    read -p "按Enter继续..."
}

# 显示最近的集群日志
show_cluster_logs() {
    echo ""
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo "最近的集群日志 (最近100行)"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo ""
    ssh "$CEPH_USER@$ADMIN_NODE" "sudo journalctl -u ceph-* --no-pager -n 100" 2>/dev/null || echo -e "${RED}无法获取集群日志${NC}"
    echo ""
    read -p "按Enter继续..."
}

# 显示Monitor日志
show_mon_logs() {
    echo ""
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo "Monitor日志 (最近50行)"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo ""
    echo "请选择要查看的Monitor节点:"
    for i in "${!MON_NODES[@]}"; do
        echo "  $((i+1)). ${MON_NODES[$i]} (mon.node$((i+1)))"
    done
    echo "  0. 查看所有Monitor日志"
    echo ""
    read -p "请选择 [0-${#MON_NODES[@]}]: " mon_choice
    
    if [ "$mon_choice" = "0" ]; then
        for i in "${!MON_NODES[@]}"; do
            node="${MON_NODES[$i]}"
            node_name="node$((i+1))"
            echo ""
            echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
            echo "Monitor $node_name ($node) 日志:"
            echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
            ssh "$CEPH_USER@$node" "sudo journalctl -u ceph-mon@$node_name.service --no-pager -n 50" 2>/dev/null || echo -e "${RED}无法获取日志${NC}"
        done
    elif [ "$mon_choice" -ge 1 ] && [ "$mon_choice" -le "${#MON_NODES[@]}" ]; then
        idx=$((mon_choice-1))
        node="${MON_NODES[$idx]}"
        node_name="node$((idx+1))"
        echo ""
        echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        echo "Monitor $node_name ($node) 日志:"
        echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        ssh "$CEPH_USER@$node" "sudo journalctl -u ceph-mon@$node_name.service --no-pager -n 50" 2>/dev/null || echo -e "${RED}无法获取日志${NC}"
    else
        echo -e "${RED}无效的选择${NC}"
    fi
    echo ""
    read -p "按Enter继续..."
}

# 显示OSD日志
show_osd_logs() {
    echo ""
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo "OSD日志 (最近50行)"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo ""
    echo "请选择要查看的OSD节点:"
    for i in "${!OSD_NODES[@]}"; do
        echo "  $((i+1)). ${OSD_NODES[$i]}"
    done
    echo "  0. 查看所有OSD日志"
    echo ""
    read -p "请选择 [0-${#OSD_NODES[@]}]: " osd_choice
    
    if [ "$osd_choice" = "0" ]; then
        for i in "${!OSD_NODES[@]}"; do
            node="${OSD_NODES[$i]}"
            echo ""
            echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
            echo "OSD节点 $node 日志:"
            echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
            ssh "$CEPH_USER@$node" "sudo journalctl -u 'ceph-osd@*' --no-pager -n 50" 2>/dev/null || echo -e "${RED}无法获取日志${NC}"
        done
    elif [ "$osd_choice" -ge 1 ] && [ "$osd_choice" -le "${#OSD_NODES[@]}" ]; then
        idx=$((osd_choice-1))
        node="${OSD_NODES[$idx]}"
        echo ""
        echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        echo "OSD节点 $node 日志:"
        echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        ssh "$CEPH_USER@$node" "sudo journalctl -u 'ceph-osd@*' --no-pager -n 50" 2>/dev/null || echo -e "${RED}无法获取日志${NC}"
    else
        echo -e "${RED}无效的选择${NC}"
    fi
    echo ""
    read -p "按Enter继续..."
}

# 显示MGR日志
show_mgr_logs() {
    echo ""
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo "MGR日志 (最近50行)"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo ""
    echo "请选择要查看的MGR节点:"
    for i in "${!MGR_NODES[@]}"; do
        echo "  $((i+1)). ${MGR_NODES[$i]} (mgr.node$((i+1)))"
    done
    echo "  0. 查看所有MGR日志"
    echo ""
    read -p "请选择 [0-${#MGR_NODES[@]}]: " mgr_choice
    
    if [ "$mgr_choice" = "0" ]; then
        for i in "${!MGR_NODES[@]}"; do
            node="${MGR_NODES[$i]}"
            node_name="node$((i+1))"
            echo ""
            echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
            echo "MGR $node_name ($node) 日志:"
            echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
            ssh "$CEPH_USER@$node" "sudo journalctl -u ceph-mgr@$node_name.service --no-pager -n 50" 2>/dev/null || echo -e "${RED}无法获取日志${NC}"
        done
    elif [ "$mgr_choice" -ge 1 ] && [ "$mgr_choice" -le "${#MGR_NODES[@]}" ]; then
        idx=$((mgr_choice-1))
        node="${MGR_NODES[$idx]}"
        node_name="node$((idx+1))"
        echo ""
        echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        echo "MGR $node_name ($node) 日志:"
        echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        ssh "$CEPH_USER@$node" "sudo journalctl -u ceph-mgr@$node_name.service --no-pager -n 50" 2>/dev/null || echo -e "${RED}无法获取日志${NC}"
    else
        echo -e "${RED}无效的选择${NC}"
    fi
    echo ""
    read -p "按Enter继续..."
}

# 显示所有状态（快速概览）
show_all_status() {
    echo ""
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo "Ceph集群快速概览"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo ""
    
    echo "1. 集群整体状态:"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph -s" 2>/dev/null | head -15 || echo -e "${RED}无法获取${NC}"
    echo ""
    
    echo "2. Monitor状态:"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph mon stat" 2>/dev/null || echo -e "${RED}无法获取${NC}"
    echo ""
    
    echo "3. OSD状态:"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph osd stat" 2>/dev/null || echo -e "${RED}无法获取${NC}"
    echo ""
    
    echo "4. MGR状态:"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph mgr stat" 2>/dev/null || echo -e "${RED}无法获取${NC}"
    echo ""
    
    echo "5. PG状态:"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph pg stat" 2>/dev/null || echo -e "${RED}无法获取${NC}"
    echo ""
    
    echo "6. 存储使用情况:"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    ssh "$CEPH_USER@$ADMIN_NODE" "sudo -u ceph ceph df" 2>/dev/null || echo -e "${RED}无法获取${NC}"
    echo ""
    
    read -p "按Enter继续..."
}

# 主循环
while true; do
    show_menu
    read choice
    
    case $choice in
        1)
            show_cluster_status
            ;;
        2)
            show_health_detail
            ;;
        3)
            show_mon_status
            ;;
        4)
            show_osd_status
            ;;
        5)
            show_mgr_status
            ;;
        6)
            show_pg_status
            ;;
        7)
            show_pools
            ;;
        8)
            show_df
            ;;
        9)
            show_osd_tree
            ;;
        10)
            show_service_status
            ;;
        11)
            show_cluster_logs
            ;;
        12)
            show_mon_logs
            ;;
        13)
            show_osd_logs
            ;;
        14)
            show_mgr_logs
            ;;
        15)
            show_all_status
            ;;
        0)
            echo ""
            echo "退出..."
            exit 0
            ;;
        *)
            echo -e "${RED}无效的选择，请重新输入${NC}"
            sleep 1
            ;;
    esac
done

