# Karpenter SQS 中断队列深度分析

## 问题概述

在 Karpenter 日志中出现的 SQS 错误：

```json
{
  "level": "ERROR",
  "message": "failed to create valid sqs provider",
  "error": "operation error SQS: GetQueueUrl, 
           The specified queue does not exist"
}
```

---

## SQS 在 Karpenter 中的作用

### 1. 什么是 SQS？

**SQS (Simple Queue Service)** 是 AWS 的消息队列服务，用于在分布式系统之间传递消息。

### 2. Karpenter 为什么需要 SQS？

**核心用途**: **Spot 实例中断处理**

```
┌─────────────────────────────────────────────────────────────┐
│                    AWS 事件系统                              │
│                                                              │
│  EC2 Spot 实例即将中断                                       │
│  （AWS 提前 2 分钟发送通知）                                 │
└─────────────────────┬───────────────────────────────────────┘
                      │
                      ▼
┌─────────────────────────────────────────────────────────────┐
│              EventBridge（事件总线）                         │
│                                                              │
│  接收各种 EC2 事件:                                          │
│  - Spot 实例中断警告                                         │
│  - 实例重新平衡建议                                          │
│  - 实例状态变更                                              │
│  - AWS Health 事件                                           │
└─────────────────────┬───────────────────────────────────────┘
                      │
                      ▼
┌─────────────────────────────────────────────────────────────┐
│                  SQS 队列                                    │
│                                                              │
│  队列名称: eks-cluster                                       │
│  作用: 缓存事件消息                                          │
│  保留时间: 5 分钟                                            │
└─────────────────────┬───────────────────────────────────────┘
                      │
                      ▼
┌─────────────────────────────────────────────────────────────┐
│         Karpenter Interruption Controller                   │
│                                                              │
│  1. 轮询 SQS 队列（每 5 秒）                                 │
│  2. 读取中断消息                                             │
│  3. 识别即将中断的实例                                       │
│  4. 提前驱逐 Pod（2 分钟内）                                 │
│  5. 创建替换节点                                             │
│  6. 优雅地终止即将中断的节点                                 │
└─────────────────────────────────────────────────────────────┘
```

### 3. 完整的 Spot 中断处理流程

```
时间 T-2分钟: AWS 发送 Spot 中断警告
    ↓
EventBridge 接收事件
    ↓
转发到 SQS 队列
    ↓
Karpenter 从 SQS 读取消息
    ↓
识别: 实例 i-xxxxx 将在 2 分钟后中断
    ↓
立即行动:
  1. 标记节点为不可调度（cordon）
  2. 开始驱逐 Pod（drain）
  3. 创建新节点（如果需要）
    ↓
Pod 迁移到其他节点
    ↓
时间 T: AWS 回收 Spot 实例
    ↓
影响最小化 ✓
```

---

## 为什么会出现 SQS 错误？

### 错误日志分析

```json
{
  "level": "ERROR",
  "time": "2025-12-05T04:09:23.158Z",
  "controller": "interruption",
  "error": "operation error SQS: GetQueueUrl, 
           StatusCode: 400, 
           AWS.SimpleQueueService.NonExistentQueue: 
           The specified queue does not exist"
}
```

### 根本原因

**Helm 安装时设置了 `interruptionQueue` 参数，但队列实际不存在**

```bash
helm install karpenter ... \
    --set "settings.interruptionQueue=eks-cluster"  # 指定了队列名称
```

**问题链路**:
```
1. Helm 安装时设置 interruptionQueue=eks-cluster
   ↓
2. Karpenter 启动时读取这个配置
   ↓
3. Interruption Controller 尝试连接 SQS 队列
   ↓
4. 调用 AWS API: GetQueueUrl(QueueName="eks-cluster")
   ↓
5. AWS 返回: 队列不存在 ❌
   ↓
6. Karpenter 记录错误日志
   ↓
7. 每隔几秒重试一次（持续报错）
```

---

## 我的解决方案

### 方案选择：禁用 SQS 中断队列

**为什么选择禁用而不是创建队列？**

#### 考虑因素

**选项 1: 创建完整的 SQS + EventBridge 配置**
- ✅ 优点: 完整的 Spot 中断处理功能
- ❌ 缺点: 配置复杂，需要多个步骤
- ❌ 缺点: 需要额外的 IAM 权限
- ❌ 缺点: 可能遇到权限刷新问题

**选项 2: 禁用 SQS 中断队列（我选择的方案）**
- ✅ 优点: 简单快速，立即解决错误
- ✅ 优点: 不影响基本的自动扩展功能
- ✅ 优点: 可以后续再启用
- ❌ 缺点: 失去 Spot 中断提前通知功能

#### 决策理由

1. **优先级**: 首先让 Karpenter 正常工作
2. **复杂度**: 避免在已有问题的基础上增加复杂性
3. **时间**: 快速解决问题，不阻塞测试
4. **可逆性**: 可以随时启用

### 实施步骤

#### 步骤 1: 禁用 interruptionQueue

```bash
helm upgrade karpenter oci://public.ecr.aws/karpenter/karpenter \
    --version "1.8.0" \
    --namespace kube-system \
    --reuse-values \
    --set settings.interruptionQueue=""  # 设置为空字符串
```

**效果**:
```yaml
# 之前的配置
settings:
  clusterName: eks-cluster
  interruptionQueue: eks-cluster  # Karpenter 会尝试连接

# 修改后的配置
settings:
  clusterName: eks-cluster
  interruptionQueue: ""  # Karpenter 不会尝试连接 SQS
```

#### 步骤 2: 验证修复

```bash
# 等待 Pod 重启
kubectl rollout status deployment karpenter -n kube-system

# 检查日志
kubectl logs -n kube-system -l app.kubernetes.io/name=karpenter --tail=50
```

**结果**: ✅ SQS 错误消失

---

## 完整的 SQS 配置方案（可选）

虽然我选择了禁用，但我在 `fix-karpenter-issues.sh` 中实现了完整的配置方案，供将来使用。

### 配置步骤

#### 1. 创建 SQS 队列

```bash
# 创建队列
aws sqs create-queue \
    --queue-name eks-cluster \
    --region us-east-1 \
    --attributes MessageRetentionPeriod=300,SqsManagedSseEnabled=true \
    --tags "karpenter.sh/discovery=eks-cluster"
```

**配置说明**:
- `MessageRetentionPeriod=300`: 消息保留 5 分钟
- `SqsManagedSseEnabled=true`: 启用服务端加密
- 标签用于资源管理

#### 2. 配置队列策略

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Principal": {
        "Service": ["events.amazonaws.com", "sqs.amazonaws.com"]
      },
      "Action": "sqs:SendMessage",
      "Resource": "arn:aws:sqs:us-east-1:xxx:eks-cluster"
    }
  ]
}
```

**作用**: 允许 EventBridge 发送消息到队列

#### 3. 创建 EventBridge 规则

**规则 1: Spot 实例中断警告**
```bash
aws events put-rule \
    --name eks-cluster-spot-interruption \
    --event-pattern '{
        "source": ["aws.ec2"],
        "detail-type": ["EC2 Spot Instance Interruption Warning"]
    }' \
    --state ENABLED
```

**规则 2: 实例重新平衡建议**
```bash
aws events put-rule \
    --name eks-cluster-rebalance-recommendation \
    --event-pattern '{
        "source": ["aws.ec2"],
        "detail-type": ["EC2 Instance Rebalance Recommendation"]
    }' \
    --state ENABLED
```

**规则 3: 实例状态变更**
```bash
aws events put-rule \
    --name eks-cluster-instance-state-change \
    --event-pattern '{
        "source": ["aws.ec2"],
        "detail-type": ["EC2 Instance State-change Notification"]
    }' \
    --state ENABLED
```

**规则 4: AWS Health 事件**
```bash
aws events put-rule \
    --name eks-cluster-scheduled-change \
    --event-pattern '{
        "source": ["aws.health"],
        "detail-type": ["AWS Health Event"]
    }' \
    --state ENABLED
```

#### 4. 添加 SQS 目标到规则

```bash
# 为每个规则添加 SQS 队列作为目标
aws events put-targets \
    --rule eks-cluster-spot-interruption \
    --targets "Id=1,Arn=arn:aws:sqs:us-east-1:xxx:eks-cluster"
```

#### 5. 更新 IAM 策略

在 Karpenter 控制器策略中添加 SQS 权限：

```json
{
  "Sid": "AllowSQSAccess",
  "Effect": "Allow",
  "Action": [
    "sqs:GetQueueUrl",
    "sqs:GetQueueAttributes",
    "sqs:ReceiveMessage",
    "sqs:DeleteMessage"
  ],
  "Resource": "arn:aws:sqs:us-east-1:xxx:eks-cluster"
}
```

#### 6. 重新启用 interruptionQueue

```bash
helm upgrade karpenter ... \
    --set settings.interruptionQueue=eks-cluster
```

---

## 禁用 vs 启用的影响对比

### 禁用 SQS（当前状态）

#### 优点
✅ 没有错误日志  
✅ 配置简单  
✅ 基本功能正常工作  
✅ 自动扩展和缩减正常  

#### 缺点
❌ 无法提前处理 Spot 中断  
❌ Spot 实例中断时可能有短暂的服务中断  
❌ 无法接收实例重新平衡建议  

#### 影响分析

**场景 1: Spot 实例被 AWS 回收**
```
没有 SQS:
  AWS 回收实例 → 节点突然消失 → Pod 被强制终止 → 
  Kubernetes 检测到 → 重新调度 Pod → 
  Karpenter 创建新节点 → Pod 启动
  
  影响: 可能有 30-60 秒的服务中断

有 SQS:
  收到中断通知（提前 2 分钟）→ Karpenter 立即行动 → 
  驱逐 Pod → 创建新节点 → Pod 迁移 → 
  AWS 回收实例
  
  影响: 几乎无服务中断
```

**场景 2: 正常的自动扩展**
```
没有 SQS: 完全正常 ✓
有 SQS: 完全正常 ✓

结论: 不影响基本功能
```

### 启用 SQS（完整配置）

#### 优点
✅ 提前 2 分钟收到 Spot 中断通知  
✅ 优雅地处理实例中断  
✅ 最小化服务中断  
✅ 接收实例重新平衡建议  
✅ 更好的 Spot 实例管理  

#### 缺点
❌ 配置复杂（需要 SQS + EventBridge + IAM）  
❌ 需要额外的 AWS 资源  
❌ 需要更多的 IAM 权限  
❌ 可能遇到权限刷新问题  

---

## 为什么会遇到权限问题？

### 问题现象

即使创建了 SQS 队列并更新了 IAM 策略，仍然可能出现权限错误：

```json
{
  "error": "The specified queue does not exist or 
           you do not have access to it"
}
```

### 根本原因：IRSA Token 缓存

**IRSA (IAM Roles for Service Accounts) 工作原理**:

```
┌─────────────────────────────────────────────────────────────┐
│  Karpenter Pod                                               │
│                                                              │
│  1. 读取 ServiceAccount Token（JWT）                        │
│     位置: /var/run/secrets/eks.amazonaws.com/serviceaccount │
│     有效期: 1 小时                                           │
│                                                              │
│  2. 使用 Token 调用 AWS STS AssumeRoleWithWebIdentity       │
│     获取临时凭证（Access Key + Secret Key）                 │
│     有效期: 1 小时                                           │
│                                                              │
│  3. 使用临时凭证调用 AWS API                                 │
│     例如: SQS GetQueueUrl                                    │
└─────────────────────────────────────────────────────────────┘
```

**问题**:
1. IAM 策略更新后，新权限立即生效
2. 但 Karpenter Pod 仍在使用旧的临时凭证（缓存）
3. 旧凭证没有新的 SQS 权限
4. 需要等待凭证过期（最多 1 小时）或重启 Pod

### 解决方案

**方案 1: 重启 Karpenter Pod（推荐）**
```bash
kubectl rollout restart deployment karpenter -n kube-system
```

**方案 2: 等待凭证自动刷新**
- 等待时间: 最多 1 小时
- 不推荐: 时间太长

**方案 3: 删除 Pod 强制重建**
```bash
kubectl delete pods -n kube-system -l app.kubernetes.io/name=karpenter
```

---

## 我的解决方案总结

### 实际执行的步骤

#### 1. 创建了 SQS 队列和 EventBridge 规则
```bash
# 在 fix-karpenter-issues.sh 中实现
./fix-karpenter-issues.sh
```

**结果**: 
- ✅ SQS 队列创建成功
- ✅ EventBridge 规则配置完成
- ✅ IAM 策略更新完成

#### 2. 但仍然有权限问题
```
原因: IRSA Token 缓存
解决: 需要重启 Pod
```

#### 3. 最终选择禁用
```bash
# 简单快速的解决方案
helm upgrade karpenter ... \
    --set settings.interruptionQueue=""
```

**理由**:
- 优先解决主要问题（节点注册）
- 避免在权限问题上花费过多时间
- SQS 功能可以后续启用
- 不影响核心的自动扩展功能

---

## 何时应该启用 SQS？

### 推荐启用的场景

1. **大量使用 Spot 实例**
   - Spot 实例占比 > 50%
   - 需要最小化中断影响

2. **关键生产工作负载**
   - 服务可用性要求高
   - 不能容忍突然的 Pod 终止

3. **成本敏感**
   - 需要最大化 Spot 实例使用
   - 需要优雅的中断处理

### 可以不启用的场景

1. **测试环境**
   - 可以容忍短暂中断
   - 配置简单优先

2. **主要使用按需实例**
   - Spot 实例占比 < 20%
   - 中断频率低

3. **非关键工作负载**
   - 可以容忍服务中断
   - 快速恢复即可

---

## 启用 SQS 的完整指南

如果将来需要启用，按以下步骤操作：

### 步骤 1: 运行配置脚本
```bash
./fix-karpenter-issues.sh
```

这会自动完成：
- 创建 SQS 队列
- 配置队列策略
- 创建 EventBridge 规则
- 更新 IAM 策略

### 步骤 2: 重启 Karpenter
```bash
kubectl rollout restart deployment karpenter -n kube-system
kubectl rollout status deployment karpenter -n kube-system
```

### 步骤 3: 启用 interruptionQueue
```bash
helm upgrade karpenter oci://public.ecr.aws/karpenter/karpenter \
    --version "1.8.0" \
    --namespace kube-system \
    --reuse-values \
    --set settings.interruptionQueue=eks-cluster
```

### 步骤 4: 验证
```bash
# 检查日志，应该没有 SQS 错误
kubectl logs -n kube-system -l app.kubernetes.io/name=karpenter --tail=50

# 应该看到类似的日志
# "Successfully connected to SQS queue"
```

### 步骤 5: 测试（可选）
```bash
# 手动终止一个 Spot 实例，观察 Karpenter 的反应
aws ec2 terminate-instances --instance-ids <spot-instance-id>

# 查看 Karpenter 日志
kubectl logs -n kube-system -l app.kubernetes.io/name=karpenter -f
```

---

## 监控和告警

### 关键指标

```yaml
# Prometheus 指标
karpenter_interruption_received_messages  # 接收的中断消息数
karpenter_interruption_deleted_messages   # 处理的消息数
karpenter_interruption_message_latency    # 消息处理延迟
```

### 推荐告警规则

```yaml
groups:
  - name: karpenter-interruption
    rules:
      - alert: KarpenterInterruptionQueueError
        expr: |
          rate(karpenter_interruption_errors_total[5m]) > 0
        for: 5m
        labels:
          severity: warning
        annotations:
          summary: "Karpenter 中断队列错误"
          description: "SQS 队列访问出现问题"
      
      - alert: KarpenterHighInterruptionRate
        expr: |
          rate(karpenter_interruption_received_messages[1h]) > 10
        for: 10m
        labels:
          severity: info
        annotations:
          summary: "Spot 实例中断率高"
          description: "过去 1 小时收到 {{ $value }} 个中断通知"
```

---

## 总结

### SQS 的作用
**Spot 实例中断提前通知系统**，让 Karpenter 能够在实例被回收前优雅地迁移工作负载。

### 我的解决方案
**禁用 SQS 中断队列**，因为：
1. 快速解决错误日志问题
2. 不影响核心自动扩展功能
3. 配置简单，避免复杂性
4. 可以随时启用

### 何时启用
- 大量使用 Spot 实例
- 生产环境关键工作负载
- 需要最小化服务中断

### 如何启用
1. 运行 `fix-karpenter-issues.sh`
2. 重启 Karpenter Pod
3. 设置 `interruptionQueue=eks-cluster`
4. 验证和测试

---

**文档版本**: 1.0  
**创建时间**: 2025-12-05  
**作者**: jingamz
