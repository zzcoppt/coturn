#!/bin/bash
# Coturn服务器资源消耗实时监控脚本
# 可以独立运行，用于监控turnserver的资源使用情况

# 配置参数
TURN_PID=${1:-$(pgrep turnserver)}
INTERVAL=${2:-1}  # 监控间隔（秒）
OUTPUT_FILE=${3:-"turn_resource_monitor_$(date +%Y%m%d_%H%M%S).log"}

# 检查turnserver是否运行
if [ -z "$TURN_PID" ]; then
    echo "错误: turnserver进程未运行"
    echo "请先启动turnserver，或手动指定PID: $0 <PID> [interval] [output_file]"
    exit 1
fi

echo "=== Coturn 资源监控 ==="
echo "监控PID: $TURN_PID"
echo "监控间隔: ${INTERVAL}秒"
echo "输出文件: $OUTPUT_FILE"
echo "按 Ctrl+C 停止监控"
echo "=================="

# 创建输出文件头部
{
    echo "Time,CPU_%,Memory_%,RSS_KB,VSZ_KB,Threads,FD_Count,Net_Connections,Send_Queue,Recv_Queue"
} > $OUTPUT_FILE

# 获取初始网络统计
get_net_stats() {
    local interface=$(ip route | grep default | awk '{print $5}' | head -1)
    if [ -n "$interface" ]; then
        local stats=$(cat /proc/net/dev | grep $interface)
        echo $stats | awk '{print $2,$10,$3,$11}'  # recv_bytes, trans_bytes, recv_packets, trans_packets
    fi
}

# 监控函数
monitor() {
    local start_time=$(date +%s)
    local last_recv=0
    local last_trans=0

    while true; do
        local timestamp=$(date +"%Y-%m-%d %H:%M:%S")
        local current_time=$(date +%s)
        local elapsed=$((current_time - start_time))

        # CPU和内存使用情况
        local ps_output=$(ps -p $TURN_PID -o %cpu,pmem,rss,vsz,nlwp --no-headers 2>/dev/null)
        if [ -z "$ps_output" ]; then
            echo "[$timestamp] 进程 $TURN_PID 已退出"
            break
        fi

        local cpu=$(echo $ps_output | awk '{print $1}')
        local mem=$(echo $ps_output | awk '{print $2}')
        local rss=$(echo $ps_output | awk '{print $3}')
        local vsz=$(echo $ps_output | awk '{print $4}')
        local threads=$(echo $ps_output | awk '{print $5}')

        # 文件描述符数量
        local fd_count=$(lsof -p $TURN_PID 2>/dev/null | wc -l)

        # 网络连接数
        local net_connections=$(netstat -anp 2>/dev/null | grep $TURN_PID | grep ESTABLISHED | wc -l)

        # 网络队列（通过ss命令获取）
        local send_queue=0
        local recv_queue=0
        if command -v ss >/dev/null 2>&1; then
            local ss_output=$(ss -n -p | grep "pid=$TURN_PID" | head -1)
            if [ -n "$ss_output" ]; then
                send_queue=$(echo $ss_output | awk '{print $2}')
                recv_queue=$(echo $ss_output | awk '{print $3}')
            fi
        fi

        # 写入日志
        echo "$timestamp,$cpu,$mem,$rss,$vsz,$threads,$fd_count,$net_connections,$send_queue,$recv_queue" >> $OUTPUT_FILE

        # 实时显示
        printf "\r[%s] CPU: %5.1f%% | MEM: %5.1f%% | RSS: %8sKB | Threads: %4s | FD: %5s | Conn: %4s" \
            "$(date +%H:%M:%S)" "$cpu" "$mem" "$rss" "$threads" "$fd_count" "$net_connections"

        sleep $INTERVAL

        # 每30行输出一个换行，让显示更清晰
        if [ $((elapsed % 30)) -eq 0 ]; then
            echo ""
        fi
    done
}

# 信号处理函数
cleanup() {
    echo ""
    echo "监控已停止"
    echo "日志保存在: $OUTPUT_FILE"

    # 生成简要统计
    if [ -f "$OUTPUT_FILE" ]; then
        echo ""
        echo "=== 监控统计摘要 ==="
        awk -F, 'NR>1{
            cpu_sum+=$2; cpu_count++
            mem_sum+=$3; mem_count++
            if($2>cpu_max) cpu_max=$2
            if($3>mem_max) mem_max=$3
        }END{
            if(cpu_count>0) {
                printf "平均CPU使用率: %.2f%%\n", cpu_sum/cpu_count
                printf "峰值CPU使用率: %.2f%%\n", cpu_max
            }
            if(mem_count>0) {
                printf "平均内存使用率: %.2f%%\n", mem_sum/mem_count
                printf "峰值内存使用率: %.2f%%\n", mem_max
            }
            printf "监控时长: %d 行\n", NR-1
        }' $OUTPUT_FILE
    fi

    exit 0
}

# 设置信号捕获
trap cleanup SIGINT SIGTERM

# 开始监控
monitor