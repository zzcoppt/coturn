#!/bin/bash
# Coturn高流量压力测试脚本
# 用于测试coturn在高负载下的流量转发能力和极限性能

# 配置参数
TURN_SERVER=${1:-"127.0.0.1"}
TEAM_SIZE=${2:-100}        # 并发客户端数量
PACKETS_PER_CLIENT=${3:-5000} # 每个客户端发送的数据包数量
PACKET_SIZE=${4:-1024}     # 数据包大小（字节）
DURATION=${5:-300}         # 测试持续时间（秒）

# 日志和输出目录
LOG_DIR="./high_traffic_logs"
TIMESTAMP=$(date +%Y%m%d_%H%M%S)
mkdir -p $LOG_DIR

echo "=== Coturn 高流量压力测试 ==="
echo "开始时间: $(date)"
echo "目标服务器: $TURN_SERVER"
echo "并发客户端数: $TEAM_SIZE"
echo "每客户端数据包: $PACKETS_PER_CLIENT"
echo "数据包大小: $PACKET_SIZE 字节"
echo "预计总流量: $((TEAM_SIZE * PACKETS_PER_CLIENT * PACKET_SIZE / 1024 / 1024)) MB"
echo "======================================"

# 检查turnserver是否运行
TURN_PID=$(pgrep turnserver)
if [ -z "$TURN_PID" ]; then
    echo "错误: turnserver未运行"
    exit 1
fi

# 启动资源监控
echo "启动资源监控..."
./resource_monitor.sh $TURN_PID 1 "$LOG_DIR/resource_monitor_$TIMESTAMP.log" &
MONITOR_PID=$!

# 网络流量监控
start_net_monitor() {
    local net_log="$LOG_DIR/network_stats_$TIMESTAMP.log"
    echo "Time,Interface,Rx_Bytes,Tx_Bytes,Rx_Packets,Tx_Packets,Rx_MB,Tx_MB" > $net_log

    while [ $SECONDS -lt $DURATION ]; do
        local timestamp=$(date +"%Y-%m-%d %H:%M:%S")

        # 获取主网络接口统计
        for iface in $(ip link show | grep 'state UP' | awk -F': ' '{print $2}' | grep -v lo); do
            local stats=$(cat /proc/net/dev | grep $iface)
            if [ -n "$stats" ]; then
                local rx_bytes=$(echo $stats | awk '{print $2}')
                local tx_bytes=$(echo $stats | awk '{print $10}')
                local rx_packets=$(echo $stats | awk '{print $3}')
                local tx_packets=$(echo $stats | awk '{print $11}')
                local rx_mb=$(echo "scale=2; $rx_bytes / 1024 / 1024" | bc -l 2>/dev/null || echo "0")
                local tx_mb=$(echo "scale=2; $tx_bytes / 1024 / 1024" | bc -l 2>/dev/null || echo "0")

                echo "$timestamp,$iface,$rx_bytes,$tx_bytes,$rx_packets,$tx_packets,$rx_mb,$tx_mb" >> $net_log
            fi
        done

        sleep 1
    done
}

# 启动网络监控
start_net_monitor &
NET_MON_PID=$!

# 分批启动客户端，避免瞬间冲击
echo "开始分批启动客户端..."

# 计算批次大小
BATCH_SIZE=20
BATCH_INTERVAL=5  # 批次间隔（秒）
TOTAL_BATCHES=$(((TEAM_SIZE + BATCH_SIZE - 1) / BATCH_SIZE))
CLIENT_PIDS=()

for ((batch=1; batch<=TOTAL_BATCHES; batch++)); do
    echo "启动第 $batch/$TOTAL_BATCHES 批客户端..."

    # 计算当前批次的客户端数量
    local start_idx=$(((batch-1) * BATCH_SIZE))
    local end_idx=$((batch * BATCH_SIZE))
    if [ $end_idx -gt $TEAM_SIZE ]; then
        end_idx=$TEAM_SIZE
    fi
    local current_batch_size=$((end_idx - start_idx))

    # 启动当前批次的客户端
    for ((i=start_idx; i<end_idx; i++)); do
        # 每个客户端使用不同的日志文件
        local client_log="$LOG_DIR/client_${i}_$TIMESTAMP.log"

        # 启动客户端进程
        PATH=examples/bin/:../bin/:bin/:${PATH} turnutils_uclient \
            -n $PACKETS_PER_CLIENT \
            -m 1 \
            -l $PACKET_SIZE \
            -e 127.0.0.1 \
            -g -X \
            $TURN_SERVER > $client_log 2>&1 &

        CLIENT_PIDS+=($!)
    done

    echo "已启动 $current_batch_size 个客户端，当前总客户端数: ${#CLIENT_PIDS[@]}"

    # 批次间等待
    if [ $batch -lt $TOTAL_BATCHES ]; then
        sleep $BATCH_INTERVAL
    fi
done

echo "所有客户端已启动，开始数据传输阶段..."
echo "测试进行中，持续时间: ${DURATION}秒"

# 监控测试进度
elapsed=0
while [ $elapsed -lt $DURATION ]; do
    # 检查仍在运行的客户端数量
    running_clients=0
    for pid in "${CLIENT_PIDS[@]}"; do
        if kill -0 $pid 2>/dev/null; then
            running_clients=$((running_clients + 1))
        fi
    done

    echo "[$(date +%H:%M:%S)] 进度: $elapsed/${DURATION}秒 | 活跃客户端: $running_clients"

    # 每20秒输出一次详细统计
    if [ $((elapsed % 20)) -eq 0 ]; then
        # 获取当前系统资源使用
        cpu=$(ps -p $TURN_PID -o %cpu --no-headers 2>/dev/null | awk '{print $1}')
        mem=$(ps -p $TURN_PID -o %mem --no-headers 2>/dev/null | awk '{print $1}')
        if [ -n "$cpu" ]; then
            echo "  TURN服务器资源状态 - CPU: ${cpu}% | 内存: ${mem}%"
        fi
    fi

    sleep 5
    elapsed=$((elapsed + 5))
done

# 等待所有客户端完成
echo "等待所有客户端完成..."
for pid in "${CLIENT_PIDS[@]}"; do
    wait $pid 2>/dev/null
done

# 停止监控
kill $MONITOR_PID 2>/dev/null
kill $NET_MON_PID 2>/dev/null

# 强制清理可能残留的客户端进程
pkill -f turnutils_uclient 2>/dev/null

# 生成测试报告
echo ""
echo "生成测试报告..."
REPORT_FILE="$LOG_DIR/high_traffic_report_$TIMESTAMP.txt"

{
    echo "=== Coturn 高流量压力测试报告 ==="
    echo "测试开始时间: $(date -d @$(($(date +%s) - DURATION)) +%Y-%m-%d\ %H:%M:%S)"
    echo "测试结束时间: $(date +%Y-%m-%d\ %H:%M:%S)"
    echo "测试持续时间: $DURATION 秒"
    echo "==========================================="
    echo ""
    echo "测试配置:"
    echo "  TURN服务器: $TURN_SERVER"
    echo "  并发客户端数: $TEAM_SIZE"
    echo "  每客户端数据包数: $PACKETS_PER_CLIENT"
    echo "  数据包大小: $PACKET_SIZE 字节"
    echo "  理论总流量: $((TEAM_SIZE * PACKETS_PER_CLIENT * PACKET_SIZE / 1024 / 1024)) MB"
    echo ""
    echo "测试结果统计:"
} > $REPORT_FILE

# 分析客户端日志
total_sent=0
total_recv=0
total_errors=0

for ((i=0; i<TEAM_SIZE; i++)); do
    local client_log="$LOG_DIR/client_${i}_$TIMESTAMP.log"
    if [ -f "$client_log" ]; then
        # 提取发送和接收的统计
        sent=$(grep -E "sent|send" "$client_log" | grep -E "[0-9]+ packets" | tail -1 | grep -oE "[0-9]+" | head -1)
        recv=$(grep -E "received|recv" "$client_log" | grep -E "[0-9]+ packets" | tail -1 | grep -oE "[0-9]+" | head -1)
        errors=$(grep -c "ERROR" "$client_log" 2>/dev/null || echo 0)

        if [ -n "$sent" ] && [ "$sent" -gt 0 ]; then
            total_sent=$((total_sent + sent))
        fi
        if [ -n "$recv" ] && [ "$recv" -gt 0 ]; then
            total_recv=$((total_recv + recv))
        fi
        total_errors=$((total_errors + errors))
    fi
done

{
    echo "  总发送数据包: $total_sent"
    echo "  总接收数据包: $total_recv"
    echo "  错误数量: $total_errors"
    echo "  数据包丢失率: $(echo "scale=2; ($total_sent - $total_recv) * 100 / $total_sent" | bc -l 2>/dev/null || echo "N/A")%"
    echo ""
    echo "性能指标:"
} >> $REPORT_FILE

# 分析资源使用情况
if [ -f "$LOG_DIR/resource_monitor_$TIMESTAMP.log" ]; then
    {
        awk -F, 'NR>1{
            cpu_sum+=$2; cpu_count++
            mem_sum+=$3; mem_count++
            if($2>cpu_max) cpu_max=$2
            if($3>mem_max) mem_max=$3
        }END{
            if(cpu_count>0) {
                printf "  平均CPU使用率: %.2f%%\n", cpu_sum/cpu_count
                printf "  峰值CPU使用率: %.2f%%\n", cpu_max
            }
            if(mem_count>0) {
                printf "  平均内存使用率: %.2f%%\n", mem_sum/mem_count
                printf "  峰值内存使用率: %.2f%%\n", mem_max
            }
            printf "  监控样本数: %d\n", NR-1
        }' "$LOG_DIR/resource_monitor_$TIMESTAMP.log"
    } >> $REPORT_FILE
fi

# 分析网络流量
if [ -f "$LOG_DIR/network_stats_$TIMESTAMP.log" ]; then
    {
        echo ""
        echo "网络流量统计:"
        # 计算总流量
        awk -F, '
        NR>1 && NR==2 {
            rx_start=$3; tx_start=$4
        }
        NR>1 {
            rx_end=$3; tx_end=$4
        }
        END{
            rx_total=(rx_end - rx_start) / 1024 / 1024
            tx_total=(tx_end - tx_start) / 1024 / 1024
            printf "  总接收流量: %.2f MB\n", rx_total
            printf "  总发送流量: %.2f MB\n", tx_total
            printf "  总流量: %.2f MB\n", rx_total + tx_total
        }' "$LOG_DIR/network_stats_$TIMESTAMP.log"
    } >> $REPORT_FILE
fi

{
    echo ""
    echo "问题诊断:"
    if [ $total_errors -gt 0 ]; then
        echo "  ✓ 检测到 $total_errors 个错误，建议检查错误日志"
    else
        echo "  ✓ 未发现错误"
    fi

    if [ -n "$cpu_max" ] && [ "$(echo "$cpu_max > 80" | bc -l 2>/dev/null || echo 0)" -eq 1 ]; then
        echo "  ⚠ CPU使用率峰值超过80%，可能存在性能瓶颈"
    fi

    if [ -n "$mem_max" ] && [ "$(echo "$mem_max > 80" | bc -l 2>/dev/null || echo 0)" -eq 1 ]; then
        echo "  ⚠ 内存使用率峰值超过80%，可能存在内存泄漏"
    fi

    if [ -n "$total_sent" ] && [ -n "$total_recv" ] && [ $total_sent -gt 0 ]; then
        loss_rate=$(echo "scale=2; ($total_sent - $total_recv) * 100 / $total_sent" | bc -l 2>/dev/null || echo 0)
        if [ "$(echo "$loss_rate > 5" | bc -l 2>/dev/null || echo 0)" -eq 1 ]; then
            echo "  ⚠ 数据包丢失率超过5%，可能存在网络或处理能力问题"
        fi
    fi

    echo ""
    echo "优化建议:"
    echo "  1. 根据测试结果调整TURN服务器的配置参数"
    echo "  2. 考虑启用多进程模式以提高并发处理能力"
    echo "  3. 适当调整系统参数：文件描述符限制、网络缓冲区大小等"
    echo "  4. 如需要更高性能，可考虑负载均衡或多实例部署"
    echo ""
    echo "==========================================="
} >> $REPORT_FILE

echo ""
echo "测试完成！"
echo "报告文件: $REPORT_FILE"
echo "详细日志: $LOG_DIR"

# 显示简要结果
echo ""
echo "=== 测试简要结果 ==="
grep -E "(总发送数据包|总接收数据包|错误数量|平均CPU使用率|峰值CPU使用率|总流量)" $REPORT_FILE