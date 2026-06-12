#!/bin/bash
# RT隔离核一键优化脚本 | 目标CPU11，业务核0-10
# 适配Ubuntu/Debian、PREEMPT-RT、EtherCAT/iperf网络负载
ISOL_CPU=11
ALLOWED_CPUS="0-10"

# ====================== 1. 关闭irqbalance（中断均衡服务，隔离核必关）======================
systemctl stop irqbalance 2>/dev/null
systemctl disable irqbalance 2>/dev/null
echo "✅ 已关闭并禁用 irqbalance"

# ====================== 2. 所有硬件中断绑定到 0-10（改用list格式，兼容性拉满）======================
for IRQ_NUM in $(grep '^[0-9]:' /proc/interrupts | cut -d: -f1); do
    echo "$ALLOWED_CPUS" > /proc/irq/$IRQ_NUM/smp_affinity_list 2>/dev/null
done
echo "✅ 所有硬件中断已迁移至 ${ALLOWED_CPUS}"

# ====================== 3. 网卡RX/TX队列绑定（ens/enp/eth全兼容）======================
for NET_QUEUE in /sys/class/net/*/queues/rx-* /sys/class/net/*/queues/tx-*; do
    [ -f "$NET_QUEUE/smp_affinity_list" ] && echo "$ALLOWED_CPUS" > "$NET_QUEUE" 2>/dev/null
done
echo "✅ 网卡收发队列已迁移至 ${ALLOWED_CPUS}"

# ====================== 4. 网卡专项优化（解决网络软中断峰值）======================
# 自动获取物理网卡（排除lo本地回环）
NET_DEV=$(ls /sys/class/net/ | grep -v lo | head -n1)
if [ -n "$NET_DEV" ]; then
    # 关闭中断合并、自适应、网卡省电，大幅减少突发软中断
    ethtool -C "$NET_DEV" rx-usecs 0 tx-usecs 0 adaptive-rx off adaptive-tx off 2>/dev/null
    ethtool -K "$NET_DEV" wol off 2>/dev/null
    echo "✅ 网卡 ${NET_DEV} 中断合并/省电已关闭"
fi

# ====================== 5. 迁移CPU11上无关用户/内核线程（保留必要内核线程）======================
# 过滤规则：保留 migration/rcuc/ktimers/cpuhp/idle 核心线程，其余全部迁出
ps -eo pid,comm,psr | awk -v cpu="$ISOL_CPU" \
'$3==cpu && $2!~/^(migration|rcuc|ktimers|cpuhp|idle|irq_work)/ {print $1}' | while read PID; do
    taskset -c $ALLOWED_CPUS -p "$PID" 2>/dev/null
done
echo "✅ 非必要线程已移出 CPU${ISOL_CPU}"

# ====================== 6. RCU线程差异化处理（关键：不迁移本核rcuc）======================
# 仅迁移全局RCU后台线程(rcu_sched/rcu_bh)，保留 rcuc/11 在本核
ps -eo pid,comm | grep -E 'rcu_sched|rcu_bh' | awk '{print $1}' | while read PID; do
    taskset -c $ALLOWED_CPUS -p "$PID" 2>/dev/null
done
echo "✅ 全局RCU后台线程已迁移，本核rcuc保留"

# ====================== 7. 软中断 ksoftirqd 整体迁出（根治软中断漂移）======================
ps -eo pid,comm | grep ksoftirqd | awk '{print $1}' | while read PID; do
    taskset -c $ALLOWED_CPUS -p "$PID" 2>/dev/null
done
echo "✅ 所有软中断线程 ksoftirqd 已迁移"

# ====================== 8. 工作队列kworker加固（配合GRUB参数）======================
ps -eo pid,comm,psr | awk -v cpu="$ISOL_CPU" '$3==cpu && $2=="kworker" {print $1}' | while read PID; do
    taskset -c $ALLOWED_CPUS -p "$PID" 2>/dev/null
done
echo "✅ 漂移的kworker已移出 CPU${ISOL_CPU}"

# ====================== 9. RT内核系统调参（压低调度/RCU/内存峰值）======================
sysctl -w kernel.timer_migration=0          # 禁止定时器迁移
sysctl -w kernel.sched_rt_runtime_us=-1    # 实时线程无带宽限制
sysctl -w kernel.nmi_watchdog=0            # 关闭NMI看门狗
sysctl -w kernel.hung_task_timeout_secs=0   # 关闭死锁检测
sysctl -w vm.swappiness=0                  # 禁用交换倾向
sysctl -w vm.min_free_kbytes=524288        # 预留内存，减少直接回收
echo "✅ RT内核、调度、RCU、内存参数已优化"



# ====================== 执行收尾 ======================
echo -e "\n====================================="
echo "          CPU${ISOL_CPU} 隔离优化完成"
echo "  中断/软中断/线程/网卡/内核参数 全部加固"
echo "====================================="
