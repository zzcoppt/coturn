# Coturn 流量转发压力测试指南

本目录performance/包含了用于测试 Coturn TURN 服务器流量转发能力和资源消耗的测试脚本。

## 脚本说明

### 1. performance_test.sh - 综合性能测试
用于执行 Coturn 的综合性能测试，包含多种流量场景。

**使用方法：**
```bash
./performance_test.sh [TURN_SERVER_IP] [TURN_PORT] [TEST_DURATION]
```

**参数说明：**
- `TURN_SERVER_IP`: TURN服务器地址（默认: 127.0.0.1）
- `TURN_PORT`: TURN服务器端口（默认: 3478）
- `TEST_DURATION`: 测试持续时间（秒，默认: 300）

**测试场景：**
1. 基础UDP流量测试 - 50个并发客户端，每个发送5000个171字节包
2. 大包UDP测试 - 30个并发客户端，每个发送2000个1200字节包
3. 高并发小包测试 - 100个并发客户端，每个发送10000个64字节包
4. TCP流量测试 - 20个并发客户端，每个发送2000个1024字节包
5. TLS安全连接测试 - 20个并发客户端，每个发送1000个512字节包

### 2. resource_monitor.sh - 资源监控
实时监控 Coturn 服务器的资源使用情况。

**使用方法：**
```bash
# 自动检测 turnserver 进程
./resource_monitor.sh

# 指定进程ID
./resource_monitor.sh <PID>

# 指定监控间隔和输出文件
./resource_monitor.sh <PID> <INTERVAL_SECONDS> <OUTPUT_FILE>
```

**监控指标：**
- CPU使用率 (%)
- 内存使用率 (%)
- RSS内存 (KB)
- 虚拟内存 (KB)
- 线程数
- 文件描述符数量
- 网络连接数
- 发送/接收队列大小

### 3. high_traffic_test.sh - 高流量压力测试
专门用于测试 Coturn 在高负载下的极限性能。

**使用方法：**
```bash
./high_traffic_test.sh [TURN_SERVER] [CLIENT_COUNT] [PACKETS_PER_CLIENT] [PACKET_SIZE] [DURATION]
```

**参数说明：**
- `TURN_SERVER`: TURN服务器地址（默认: 127.0.0.1）
- `CLIENT_COUNT`: 并发客户端数量（默认: 100）
- `PACKETS_PER_CLIENT`: 每个客户端发送的数据包数量（默认: 5000）
- `PACKET_SIZE`: 数据包大小（字节，默认: 1024）
- `DURATION`: 测试持续时间（秒，默认: 300）

**特点：**
- 分批启动客户端，避免瞬间冲击
- 实时监控资源使用和网络流量
- 生成详细的性能分析报告

## 测试前准备

1. **启动 Coturn 服务器**
   ```bash
   turnserver -c turnserver.conf
   ```

2. **确保系统资源充足**
   - 增加文件描述符限制：`ulimit -n 65536`
   - 调整网络参数（如需要）

3. **安装必要的工具**
   ```bash
   # Ubuntu/Debian
   sudo apt-get install bc gnuplot

   # CentOS/RHEL
   sudo yum install bc gnuplot
   ```

## 测试执行步骤

### 基础性能测试
```bash
# 进入performance测试目录
cd examples/scripts/performance

# 执行5分钟的快速测试
./performance_test.sh 127.0.0.1 3478 300

# 查看测试报告
cat turn_test_logs/performance_report_*.txt
```

### 资源监控（独立运行）
```bash
# 进入performance测试目录
cd examples/scripts/performance

# 在一个终端启动监控
./resource_monitor.sh &

# 在另一个终端运行测试
./high_traffic_test.sh

# 测试结束后 Ctrl+C 停止监控
```

### 高流量压力测试
```bash
# 进入performance测试目录
cd examples/scripts/performance

# 测试1000个并发客户端
./high_traffic_test.sh 127.0.0.1 1000 5000 512 600

# 查看测试结果
tail -f high_traffic_logs/high_traffic_report_*.txt
```

## 结果分析

### 关键性能指标

1. **吞吐量**
   - 实际转发的数据包数量
   - 数据包丢失率
   - 网络流量统计

2. **资源消耗**
   - CPU使用率（平均/峰值）
   - 内存使用率（平均/峰值）
   - 文件描述符使用情况
   - 网络连接数

3. **错误统计**
   - 连接失败数
   - 超时错误
   - 其他异常

### 性能优化建议

根据测试结果，可以：

1. **CPU优化**
   - 启用多进程模式：`--total-quota`
   - 增加 CPU 核心数
   - 优化编译选项

2. **内存优化**
   - 调整内存限制参数
   - 检查内存泄漏
   - 优化数据结构

3. **网络优化**
   - 调整系统网络缓冲区
   - 启用 zerocopy（如支持）
   - 配置 keepalive 参数

4. **并发优化**
   - 增加文件描述符限制
   - 调整最大连接数
   - 使用负载均衡

## 常见问题

### Q: 测试时出现 "Too many open files" 错误？
A: 增加文件描述符限制：
```bash
ulimit -n 65536
```

### Q: 无法连接到 TURN 服务器？
A: 检查：
- TURN服务器是否正常运行
- 防火墙设置
- 认证配置是否正确

### Q: 测试结果中显示大量丢包？
A: 可能原因：
- 网络带宽不足
- 服务器处理能力达到上限
- 系统负载过高

### Q: 如何生成性能图表？
A: 安装 gnuplot 后，脚本会自动生成 .png 格式的图表文件。

## 高级用法

### 自定义测试场景
修改 `performance_test.sh` 中的 `test_types` 数组，调整测试参数。

### 持续监控
```bash
# 24小时持续监控
nohup ./resource_monitor.sh $(pgrep turnserver) 60 monitor_$(date +%Y%m%d).log &
```

### 压力测试集成
可以将测试脚本集成到 CI/CD 流程中，用于性能回归测试。

## 注意事项

1. 测试会对服务器产生较大负载，建议在测试环境执行
2. 监控数据会保存到日志文件，注意磁盘空间
3. 高并发测试可能耗尽系统资源，请谨慎设置参数
4. 测试完成后记得清理进程和临时文件

## 参考配置示例

**turnserver.conf 性能调优配置：**
```
# 增加并发连接数
max-bps 104857600
total-quota 1000

# 禁用不必要的日志
log-file=/dev/null
verbose

# 启用性能优化
no-cli
no-multicast-peers
no-stun
no-tcp-relay
```