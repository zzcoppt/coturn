#!/bin/bash
# Coturn流量转发压力测试和资源监控脚本
# 用于测试coturn的转发能力并分析资源消耗

# 配置参数
TURN_SERVER=${1:-"127.0.0.1"}
TURN_PORT=${2:-"3478"}
TEST_DURATION=${3:-300}  # 测试持续时间（秒）
LOG_DIR="./turn_test_logs"
TIMESTAMP=$(date +%Y%m%d_%H%M%S)
REPORT_FILE="$LOG_DIR/performance_report_$TIMESTAMP.txt"

# 创建日志目录
mkdir -p $LOG_DIR

echo "=== Coturn 性能测试开始 ===" | tee $REPORT_FILE
echo "时间: $(date)" | tee -a $REPORT_FILE
echo "TURN服务器: $TURN_SERVER:$TURN_PORT" | tee -a $REPORT_FILE
echo "测试持续时间: ${TEST_DURATION}秒" | tee -a $REPORT_FILE
echo "========================================" | tee -a $REPORT_FILE

# 获取turnserver的初始PID
TURN_PID=$(pgrep turnserver)
if [ -z "$TURN_PID" ]; then
    echo "错误: turnserver进程未运行" | tee -a $REPORT_FILE
    exit 1
fi
echo "turnserver PID: $TURN_PID" | tee -a $REPORT_FILE

# 启动资源监控（后台运行）
echo "启动资源监控..." | tee -a $REPORT_FILE
monitor_resources() {
    local monitor_log="$LOG_DIR/resource_monitor_$TIMESTAMP.log"
    local cpu_dat="$LOG_DIR/cpu_usage_$TIMESTAMP.dat"
    local mem_dat="$LOG_DIR/memory_usage_$TIMESTAMP.dat"
    local net_dat="$LOG_DIR/network_usage_$TIMESTAMP.dat"

    # 初始化数据文件
    echo "Timestamp,CPU_%,Memory_MB,RSS_MB,VSZ_MB,Connections,Packets/sec,Bytes/sec" > $cpu_dat
    echo "Timestamp,Net_Recv_KB/s,Net_Trans_KB/s,Total_Recv_MB,Total_Trans_MB" > $net_dat

    # 记录初始网络统计
    if [ -f /proc/net/dev ]; then
        grep -E "(eth|en|wl)" /proc/net/dev | head -1 > /tmp/net_initial_$TIMESTAMP
    fi

    while [ $SECONDS -lt $TEST_DURATION ]; do
        local timestamp=$(date +"%Y-%m-%d %H:%M:%S")
        local elapsed=$SECONDS

        # CPU和内存使用情况
        if command -v ps >/dev/null 2>&1; then
            local stats=$(ps -p $TURN_PID -o %cpu,pmem,rss,vsz --no-headers 2>/dev/null)
            if [ -n "$stats" ]; then
                local cpu=$(echo $stats | awk '{print $1}')
                local pmem=$(echo $stats | awk '{print $2}')
                local rss=$(echo $stats | awk '{print $3}')
                local vsz=$(echo $stats | awk '{print $4}')
                local mem_mb=$(free -m | awk 'NR==2{printf "%.1f", $3}')

                echo "$elapsed,$cpu,$mem_mb,$rss,$vsz" >> $cpu_dat

                # 连接数
                local connections=$(netstat -anp 2>/dev/null | awk '/ESTABLISHED/ && /turnserver/ {count++} END {print count+0}')

                echo "[$timestamp] CPU: ${cpu}% | Memory: ${mem_mb}MB | RSS: ${rss}KB | Connections: $connections" >> $monitor_log
            fi
        fi

        # 网络流量统计
        if [ -f /proc/net/dev ]; then
            local net_stats=$(grep -E "(eth|en|wl)" /proc/net/dev | head -1)
            if [ -n "$net_stats" ]; then
                local recv_bytes=$(echo $net_stats | awk '{print $2}')
                local trans_bytes=$(echo $net_stats | awk '{print $10}')
                local recv_kb=$((recv_bytes / 1024))
                local trans_kb=$((trans_bytes / 1024))

                echo "$timestamp,$recv_kb,$trans_kb" >> $net_dat
            fi
        fi

        sleep 1
    done
}

# 启动多个并发客户端进行流量转发测试
start_traffic_test() {
    local test_types=(
        # 基础UDP流量测试
        "-n 5000 -m 50 -l 171 -e 127.0.0.1 -g -X"
        # 大包UDP测试
        "-n 2000 -m 30 -l 1200 -e 127.0.0.1 -g -X"
        # 高并发小包测试
        "-n 10000 -m 100 -l 64 -e 127.0.0.1 -g -X"
        # TCP流量测试
        "-t -n 2000 -m 20 -l 1024 -e 127.0.0.1"
        # TLS安全连接测试
        "-T -n 1000 -m 20 -l 512 -e 127.0.0.1"
    )

    echo "开始流量转发测试..." | tee -a $REPORT_FILE

    local pids=()
    local test_idx=0

    for config in "${test_types[@]}"; do
        echo "启动测试场景 $((test_idx+1)): turnutils_uclient $config $TURN_SERVER" | tee -a $REPORT_FILE

        # 在后台启动每个测试场景
        PATH=examples/bin/:../bin/:bin/:${PATH} turnutils_uclient $config $TURN_SERVER > "$LOG_DIR/test_${test_idx}_$TIMESTAMP.log" 2>&1 &
        pids+=($!)
        test_idx=$((test_idx + 1))

        # 稍微错开启动时间
        sleep 2
    done

    # 记录测试开始时间
    local test_start_time=$(date +%s)

    # 等待测试完成或超时
    local remaining_time=$TEST_DURATION
    while [ $remaining_time -gt 0 ]; do
        local running=0
        for pid in "${pids[@]}"; do
            if kill -0 $pid 2>/dev/null; then
                running=$((running + 1))
            fi
        done

        if [ $running -eq 0 ]; then
            echo "所有测试场景已完成" | tee -a $REPORT_FILE
            break
        fi

        echo "测试进行中... 剩余时间: ${remaining_time}秒, 活跃进程: $running" | tee -a $REPORT_FILE
        sleep 10
        remaining_time=$((remaining_time - 10))
    done

    # 强制终止所有测试进程
    for pid in "${pids[@]}"; do
        if kill -0 $pid 2>/dev/null; then
            kill $pid 2>/dev/null
        fi
    done

    # 使用turnutils_uclient的包装进程也可能需要清理
    pkill -f turnutils_uclient 2>/dev/null
}

# 测试辅助函数：获取系统负载
get_system_load() {
    if [ -f /proc/loadavg ]; then
        load=$(awk '{print $1, $2, $3}' /proc/loadavg)
        echo "系统负载: $load" | tee -a $REPORT_FILE
    fi
}

# 执行测试
get_system_load
monitor_resources &
MONITOR_PID=$!

start_traffic_test

# 等待监控结束
wait $MONITOR_PID

# 收集最终统计信息
echo "" | tee -a $REPORT_FILE
echo "=== 测试完成，收集统计信息 ===" | tee -a $REPORT_FILE
get_system_load

# 汇总测试结果
echo "" | tee -a $REPORT_FILE
echo "=== 测试结果汇总 ===" | tee -a $REPORT_FILE

# 分析各测试场景的日志
for log_file in $LOG_DIR/test_*_$TIMESTAMP.log; do
    if [ -f "$log_file" ]; then
        local scenario=$(basename $log_file | cut -d'_' -f1)
        echo "" | tee -a $REPORT_FILE
        echo "--- 场景 $scenario 结果 ---" | tee -a $REPORT_FILE

        # 提取关键统计信息
        if grep -q "send" "$log_file"; then
            echo "发送统计:" | tee -a $REPORT_FILE
            grep "send" "$log_file" | tail -5 | tee -a $REPORT_FILE
        fi

        if grep -q "received" "$log_file"; then
            echo "接收统计:" | tee -a $REPORT_FILE
            grep "received" "$log_file" | tail -5 | tee -a $REPORT_FILE
        fi

        if grep -q "ERROR" "$log_file"; then
            echo "错误信息:" | tee -a $REPORT_FILE
            grep "ERROR" "$log_file" | wc -l | xargs echo "错误数量:" | tee -a $REPORT_FILE
        fi
    fi
done

# 生成资源使用报告
echo "" | tee -a $REPORT_FILE
echo "=== 资源使用分析 ===" | tee -a $REPORT_FILE

if [ -f "$LOG_DIR/cpu_usage_$TIMESTAMP.dat" ]; then
    echo "CPU使用率统计:" | tee -a $REPORT_FILE
    awk -F, 'NR>1{sum+=$2; count++} END{if(count>0) printf "平均CPU使用率: %.2f%%\n", sum/count}' "$LOG_DIR/cpu_usage_$TIMESTAMP.dat" | tee -a $REPORT_FILE
    awk -F, 'NR>1{if($2>max) max=$2} END{printf "峰值CPU使用率: %.2f%%\n", max}' "$LOG_DIR/cpu_usage_$TIMESTAMP.dat" | tee -a $REPORT_FILE

    echo "" | tee -a $REPORT_FILE
    echo "内存使用统计:" | tee -a $REPORT_FILE
    awk -F, 'NR>1{mem+=$3; if($3>mem_max) mem_max=$3} END{if(NR>2) {mem_avg=mem/(NR-1); printf "平均内存使用: %.1fMB\n峰值内存使用: %.1fMB\n", mem_avg, mem_max}}' "$LOG_DIR/cpu_usage_$TIMESTAMP.dat" | tee -a $REPORT_FILE
fi

# 计算总吞吐量
echo "" | tee -a $REPORT_FILE
echo "=== 性能建议 ===" | tee -a $REPORT_FILE

echo "1. 如果CPU使用率持续超过80%，建议：" | tee -a $REPORT_FILE
echo "   - 增加服务器CPU核心数" | tee -a $REPORT_FILE
echo "   - 启用TURN服务器的多进程模式" | tee -a $REPORT_FILE
echo "   - 优化网络栈参数" | tee -a $REPORT_FILE

echo "" | tee -a $REPORT_FILE
echo "2. 如果内存使用持续增长，建议：" | tee -a $REPORT_FILE
echo "   - 检查内存泄漏" | tee -a $REPORT_FILE
echo "   - 调整max-bps和total-quota限制" | tee -a $REPORT_FILE
echo "   - 启用内存回收机制" | tee -a $REPORT_FILE

echo "" | tee -a $REPORT_FILE
echo "3. 如果出现大量错误，建议：" | tee -a $REPORT_FILE
echo "   - 检查TURN服务器配置" | tee -a $REPORT_FILE
echo "   - 增加文件描述符限制" | tee -a $REPORT_FILE
echo "   - 调整并发连接数限制" | tee -a $REPORT_FILE

echo "" | tee -a $REPORT_FILE
echo "测试完成！详细日志保存在: $LOG_DIR" | tee -a $REPORT_FILE
echo "报告文件: $REPORT_FILE" | tee -a $REPORT_FILE

# 生成简单的可视化图表（如果支持gnuplot）
if command -v gnuplot >/dev/null 2>&1; then
    echo "" | tee -a $REPORT_FILE
    echo "生成性能图表..." | tee -a $REPORT_FILE

    # CPU使用率图表
    gnuplot -e "
    set terminal png size 800,400;
    set output '$LOG_DIR/cpu_usage_$TIMESTAMP.png';
    set title 'CPU Usage Over Time';
    set xlabel 'Time (seconds)';
    set ylabel 'CPU %';
    plot '$LOG_DIR/cpu_usage_$TIMESTAMP.dat' using 1:2 with lines title 'CPU %';
    " 2>/dev/null

    # 内存使用图表
    gnuplot -e "
    set terminal png size 800,400;
    set output '$LOG_DIR/memory_usage_$TIMESTAMP.png';
    set title 'Memory Usage Over Time';
    set xlabel 'Time (seconds)';
    set ylabel 'Memory (MB)';
    plot '$LOG_DIR/cpu_usage_$TIMESTAMP.dat' using 1:3 with lines title 'Memory MB';
    " 2>/dev/null

    echo "图表已生成在: $LOG_DIR" | tee -a $REPORT_FILE
fi

echo "" | tee -a $REPORT_FILE
echo "=== 测试结束 ===" | tee -a $REPORT_FILE