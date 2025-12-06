# SQS Spot 中断事件流程详解

## 核心问题解答

### 问题 1: 谁发送 Spot 中断事件到 SQS？

**答案**: **AWS EC2 服务**（不是 Karpenter）

### 问题 2: 访问 SQS 的权限在哪里配置？

**答案**: 在 **Karpenter 控制器的 IAM 策略**中（已在 `fix-karpenter-issues.sh` 中配置）

---

## 完整的事件流程

### 架构图

```
┌─────────────────────────────────────────────────────────────┐
│                    AWS EC2 服务                              │
│                                                              │
│  检测到 Spot 实例即将中断                                    │
│  （容量不足、价格超出、维护等原因）                          │
│                                                              │
│  生成事件:                                                   │
│  - 事件类型: EC2 Spot Instance Interruption Warning        │
│  - 实例 ID: i-xxxxx                                         │
│  - 中断时间: 2 分钟后                                        │
│  - 原因: capacity-oversubscribed                            │
└─────────────────────┬───────────────────────────────────────┘
                      │
                      │ 自动发送事件
                      │
┌─────────────────────▼───────────────────────────────────────┐
│              Amazon EventBridge（默认事件总线）              │
│                                                              │
│  接收所有 AWS 服务的事件                                     │
│  - EC2 事件                                                  │
│  - Health 事件                                               │
│  - 其他服务事件                                              │
│                                                              │
│  根据规则路由事件                                            │
└─────────────────────┬───────────────────────────────────────┘
                      │
                      │ 匹配规则
                      │
┌─────────────────────▼───────────────────────────────────────┐
│              EventBridge 规则                                │
│                                                              │
│  规则名称: eks-cluster-spot-interruption                     │
│  事件模式:                                                   │
│  {                                                           │
│    "source": ["aws.ec2"],                                   │
│    "detail-type": [                                         │
│      "EC2 Spot Instance Interruption Warning"              │
│    ]                                                         │
│  }                                                           │
│                                                              │
│  目标: SQS 队列 (eks-cluster)                                │
└─────────────────────┬───────────────────────────────────────┘
                      │
                      │ 转发事件
                      │
┌─────────────────────▼───────────────────────────────────────┐
│                  SQS 队列                                    │
│                                                              │
│  队列名称: eks-cluster                                       │
│  队列 URL: https://sqs.us-east-1.amazonaws.com/xxx/...     │
│                                                              │
│  消息内容:                                                   │
│  {                                                           │
│    "version": "0",                                          │
│    "id": "xxx",                                             │
│    "detail-type": "EC2 Spot Instance Interruption Warning",│
│    "source": "aws.ec2",                                     │
│    "time": "2025-12-05T04:30:00Z",                         │
│    "region": "us-east-1",                                   │
│    "resources": ["arn:aws:ec2:...:instance/i-xxxxx"],      │
│    "detail": {                                              │
│      "instance-id": "i-xxxxx",                             │
│      "instance-action": "terminate"                        │
│    }                                                         │
│  }                                                           │
└─────────────────────┬───────────────────────────────────────┘
                      │
                      │ 轮询读取（每 5 秒）
                      │
┌─────────────────────▼───────────────────────────────────────┐
│         Karpenter Interruption Controller                   │
│                                                              │
│  使用 IAM 角色权限访问 SQS:                                  │
│  - sqs:GetQueueUrl                                          │
│  - sqs:ReceiveMessage                                       │
│  - sqs:DeleteMessage                                        │
│                                                              │
│  处理流程:                                                   │
│  1. 读取消息                                                 │
│  2. 解析实例 ID                                              │
│  3. 查找对应的节点                                           │
│  4. 标记节点不可调度                                         │
│  5. 驱逐 Pod                                                 │
│  6. 删除消息（确认处理）                                     │
└─────────────────────────────────────────────────────────────┘
```

---

## 详细流程分解

### 阶段 1: AWS EC2 发送事件

#### 触发条件

AWS EC2 在以下情况会发送 Spot 中断警告：

1. **容量不足** (capacity-oversubscribed)
   - AWS 需要回收容量给按需实例
   - 最常见的原因

2. **价格超出** (price-exceeded)
   - Spot 价格超过你的最高出价
   - 如果设置了最高价格限制

3. **实例约束** (constraint-violation)
   - 实例类型不再可用
   - 可用区容量问题

4. **维护** (instance-stopped-by-user)
   - AWS 计划维护
   - 硬件问题

#### 事件内容示例

```json
{
  "version": "0",
  "id": "12345678-1234-1234-1234-123456789012",
  "detail-type": "EC2 Spot Instance Interruption Warning",
  "source": "aws.ec2",
  "account": "890717383483",
  "time": "2025-12-05T04:30:00Z",
  "region": "us-east-1",
  "resources": [
    "arn:aws:ec2:us-east-1:890717383483:instance/i-03fdfa47bf1bb46dc"
  ],
  "detail": {
    "instance-id": "i-03fdfa47bf1bb46dc",
    "instance-action": "terminate"
  }
}
```

#### 关键特性

- **提前通知**: 提前 2 分钟发送
- **自动发送**: 无需配置，AWS 自动发送
- **发送到**: EventBridge 默认事件总线
- **不收费**: 事件发送免费

### 阶段 2: EventBridge 接收和路由

#### EventBridge 的角色

**EventBridge** 是 AWS 的事件总线服务，类似于消息路由器：

```
所有 AWS 服务的事件
    ↓
EventBridge 默认事件总线
    ↓
根据规则匹配
    ↓
路由到目标（SQS、Lambda、SNS 等）
```

#### 规则配置

我们在 `fix-karpenter-issues.sh` 中创建的规则：

```bash
aws events put-rule \
    --name eks-cluster-spot-interruption \
    --event-pattern '{
        "source": ["aws.ec2"],
        "detail-type": ["EC2 Spot Instance Interruption Warning"]
    }' \
    --state ENABLED
```

**规则说明**:
- `source`: 只匹配来自 EC2 的事件
- `detail-type`: 只匹配 Spot 中断警告
- `state`: ENABLED 表示规则激活

#### 添加目标

```bash
aws events put-targets \
    --rule eks-cluster-spot-interruption \
    --targets "Id=1,Arn=arn:aws:sqs:us-east-1:890717383483:eks-cluster"
```

**目标说明**:
- 将匹配的事件发送到 SQS 队列
- 可以有多个目标（例如同时发送到 SNS）

### 阶段 3: SQS 队列存储消息

#### SQS 队列配置

```bash
aws sqs create-queue \
    --queue-name eks-cluster \
    --attributes MessageRetentionPeriod=300
```

**配置说明**:
- `MessageRetentionPeriod=300`: 消息保留 5 分钟
- 足够 Karpenter 处理，不会积压太多消息

#### 队列策略（关键！）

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
      "Resource": "arn:aws:sqs:us-east-1:890717383483:eks-cluster"
    }
  ]
}
```

**关键点**:
- `Principal.Service`: 允许 EventBridge 服务发送消息
- `Action`: 只允许 SendMessage 操作
- 这是**资源策略**，不是 IAM 策略

### 阶段 4: Karpenter 读取消息

#### Karpenter 的权限配置

**位置**: Karpenter 控制器的 IAM 策略

**在哪里配置**: `fix-karpenter-issues.sh` 中更新的策略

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
  "Resource": "arn:aws:sqs:us-east-1:890717383483:eks-cluster"
}
```

**权限说明**:
- `GetQueueUrl`: 通过队列名称获取队列 URL
- `GetQueueAttributes`: 获取队列属性
- `ReceiveMessage`: 读取消息
- `DeleteMessage`: 处理后删除消息

#### 权限应用流程

```
┌─────────────────────────────────────────────────────────────┐
│  Karpenter Pod                                               │
│                                                              │
│  ServiceAccount: karpenter                                  │
│  Namespace: kube-system                                     │
│                                                              │
│  Annotation:                                                │
│    eks.amazonaws.com/role-arn:                             │
│      arn:aws:iam::xxx:role/eks-cluster-karpenter           │
└─────────────────────┬───────────────────────────────────────┘
                      │
                      │ IRSA (IAM Roles for Service Accounts)
                      │
┌─────────────────────▼───────────────────────────────────────┐
│  IAM 角色: eks-cluster-karpenter                             │
│                                                              │
│  信任策略:                                                   │
│    允许 EKS OIDC Provider 假设此角色                         │
│                                                              │
│  附加策略: KarpenterControllerPolicy-eks-cluster            │
└─────────────────────┬───────────────────────────────────────┘
                      │
                      │
┌─────────────────────▼───────────────────────────────────────┐
│  KarpenterControllerPolicy-eks-cluster                      │
│                                                              │
│  包含 SQS 权限:                                              │
│  {                                                           │
│    "Sid": "AllowSQSAccess",                                 │
│    "Effect": "Allow",                                       │
│    "Action": [                                              │
│      "sqs:GetQueueUrl",                                     │
│      "sqs:ReceiveMessage",                                  │
│      "sqs:DeleteMessage"                                    │
│    ],                                                        │
│    "Resource": "arn:aws:sqs:...:eks-cluster"               │
│  }                                                           │
└─────────────────────────────────────────────────────────────┘
```

---

## 权限配置详解

### 两种不同的权限

#### 1. SQS 队列策略（资源策略）

**作用**: 控制**谁可以向队列发送消息**

**配置位置**: SQS 队列本身

**配置代码**（在 `fix-karpenter-issues.sh` 中）:

```bash
# 创建策略文档
cat > /tmp/sqs-policy.json <<EOF
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Principal": {
        "Service": ["events.amazonaws.com"]  # 允许 EventBridge
      },
      "Action": "sqs:SendMessage",
      "Resource": "${QUEUE_ARN}"
    }
  ]
}
EOF

# 应用到队列
aws sqs set-queue-attributes \
    --queue-url "${QUEUE_URL}" \
    --attributes Policy="${POLICY_JSON}"
```

**关键点**:
- 这是**队列的策略**，不是 IAM 角色的策略
- 允许 EventBridge **服务**发送消息
- 不需要指定具体的 IAM 角色或用户

#### 2. Karpenter IAM 策略（身份策略）

**作用**: 控制 **Karpenter 可以对队列做什么**

**配置位置**: Karpenter 控制器的 IAM 角色

**配置代码**（在 `fix-karpenter-issues.sh` 中）:

```bash
# 更新 IAM 策略
cat > /tmp/updated-policy.json <<EOF
{
  "Version": "2012-10-17",
  "Statement": [
    ... 其他权限 ...
    {
      "Sid": "AllowSQSAccess",
      "Effect": "Allow",
      "Action": [
        "sqs:GetQueueUrl",
        "sqs:GetQueueAttributes",
        "sqs:ReceiveMessage",
        "sqs:DeleteMessage"
      ],
      "Resource": "arn:aws:sqs:us-east-1:890717383483:eks-cluster"
    }
  ]
}
EOF

# 创建新版本
aws iam create-policy-version \
    --policy-arn "${POLICY_ARN}" \
    --policy-document file:///tmp/updated-policy.json \
    --set-as-default
```

**关键点**:
- 这是 **IAM 角色的策略**
- 授予 Karpenter **读取和删除**消息的权限
- 通过 IRSA 自动应用到 Karpenter Pod

---

## 完整的权限流程

### 发送消息（EventBridge → SQS）

```
EventBridge 尝试发送消息到 SQS
    ↓
SQS 检查队列策略
    ↓
查找: Principal.Service = "events.amazonaws.com"
    ↓
找到匹配 ✓
    ↓
允许 SendMessage 操作
    ↓
消息成功写入队列
```

**需要的配置**: SQS 队列策略（资源策略）

### 读取消息（Karpenter → SQS）

```
Karpenter Pod 尝试读取消息
    ↓
使用 ServiceAccount Token（IRSA）
    ↓
获取 IAM 角色临时凭证
    ↓
使用凭证调用 SQS ReceiveMessage API
    ↓
SQS 验证 IAM 权限
    ↓
检查 IAM 策略: AllowSQSAccess
    ↓
找到匹配 ✓
    ↓
返回消息内容
```

**需要的配置**: Karpenter IAM 策略（身份策略）

---

## 在代码中的配置位置

### 1. 队列策略配置

**文件**: `fix-karpenter-issues.sh`

**位置**: 第 50-80 行左右

```bash
# 配置队列策略，允许 EventBridge 发送消息
echo "配置队列策略..."
cat > /tmp/sqs-policy.json <<EOF
{
  "Version": "2012-10-17",
  "Id": "EC2InterruptionPolicy",
  "Statement": [
    {
      "Sid": "AllowEventBridgeToSendMessage",
      "Effect": "Allow",
      "Principal": {
        "Service": ["events.amazonaws.com", "sqs.amazonaws.com"]
      },
      "Action": "sqs:SendMessage",
      "Resource": "${QUEUE_ARN}"
    }
  ]
}
EOF

aws sqs set-queue-attributes \
    --queue-url "${QUEUE_URL}" \
    --attributes "{\"Policy\":\"$(cat /tmp/sqs-policy.json | sed 's/"/\\"/g' | tr -d '\n')\"}" \
    --region "${AWS_REGION}"
```

### 2. Karpenter IAM 策略配置

**文件**: `fix-karpenter-issues.sh`

**位置**: 第 150-250 行左右

```bash
# 创建更新后的策略文档
cat > /tmp/updated-policy.json <<EOF
{
  "Version": "2012-10-17",
  "Statement": [
    ... EC2 权限 ...
    ... IAM 权限 ...
    {
      "Sid": "AllowSQSAccess",
      "Effect": "Allow",
      "Action": [
        "sqs:GetQueueUrl",
        "sqs:GetQueueAttributes",
        "sqs:ReceiveMessage",
        "sqs:DeleteMessage"
      ],
      "Resource": "${QUEUE_ARN}"
    }
  ]
}
EOF

# 创建新的策略版本
aws iam create-policy-version \
    --policy-arn "${POLICY_ARN}" \
    --policy-document file:///tmp/updated-policy.json \
    --set-as-default
```

### 3. EventBridge 规则配置

**文件**: `fix-karpenter-issues.sh`

**位置**: 第 85-145 行左右

```bash
# 规则 1: EC2 Spot 实例中断警告
RULE_NAME_1="${CLUSTER_NAME}-spot-interruption"
aws events put-rule \
    --name "${RULE_NAME_1}" \
    --event-pattern '{"source":["aws.ec2"],"detail-type":["EC2 Spot Instance Interruption Warning"]}' \
    --state ENABLED \
    --region "${AWS_REGION}"

# 添加目标到规则
aws events put-targets \
    --rule "${RULE_NAME_1}" \
    --targets "Id=1,Arn=${QUEUE_ARN}" \
    --region "${AWS_REGION}"
```

---

## 常见问题

### Q1: 为什么需要两种策略？

**A**: 因为涉及两个不同的操作：

1. **EventBridge 发送消息** → 需要 SQS 队列策略
2. **Karpenter 读取消息** → 需要 IAM 策略

### Q2: 如果只配置了 IAM 策略会怎样？

**A**: EventBridge 无法发送消息到队列

```
EventBridge 尝试发送
    ↓
SQS 检查队列策略
    ↓
未找到允许 events.amazonaws.com 的规则 ❌
    ↓
拒绝请求
    ↓
消息无法写入队列
```

### Q3: 如果只配置了队列策略会怎样？

**A**: Karpenter 无法读取消息

```
Karpenter 尝试读取
    ↓
SQS 检查 IAM 权限
    ↓
未找到 sqs:ReceiveMessage 权限 ❌
    ↓
返回 AccessDenied 错误
    ↓
Karpenter 无法读取消息
```

### Q4: 为什么我的配置后仍然报错？

**A**: 可能是 IRSA Token 缓存问题

```bash
# 解决方案：重启 Karpenter Pod
kubectl rollout restart deployment karpenter -n kube-system

# 等待 Pod 重启
kubectl rollout status deployment karpenter -n kube-system

# 验证
kubectl logs -n kube-system -l app.kubernetes.io/name=karpenter --tail=50
```

---

## 验证配置

### 验证队列策略

```bash
# 获取队列策略
aws sqs get-queue-attributes \
    --queue-url https://sqs.us-east-1.amazonaws.com/890717383483/eks-cluster \
    --attribute-names Policy \
    --region us-east-1

# 应该看到允许 events.amazonaws.com 的策略
```

### 验证 IAM 策略

```bash
# 获取策略版本
aws iam get-policy-version \
    --policy-arn arn:aws:iam::890717383483:policy/KarpenterControllerPolicy-eks-cluster \
    --version-id v2 \
    --query 'PolicyVersion.Document.Statement[?Sid==`AllowSQSAccess`]'

# 应该看到 SQS 权限
```

### 验证 EventBridge 规则

```bash
# 列出规则
aws events list-rules --name-prefix eks-cluster --region us-east-1

# 查看规则目标
aws events list-targets-by-rule \
    --rule eks-cluster-spot-interruption \
    --region us-east-1

# 应该看到 SQS 队列作为目标
```

---

## 总结

### 事件发送者
**AWS EC2 服务** 自动发送 Spot 中断事件到 EventBridge

### 事件流程
```
AWS EC2 → EventBridge → SQS 队列 → Karpenter
```

### 权限配置

**两个关键配置**:

1. **SQS 队列策略**（资源策略）
   - 允许 EventBridge 发送消息
   - 配置在队列本身
   - 在 `fix-karpenter-issues.sh` 中配置

2. **Karpenter IAM 策略**（身份策略）
   - 允许 Karpenter 读取和删除消息
   - 配置在 IAM 角色中
   - 在 `fix-karpenter-issues.sh` 中更新

### 配置位置
所有配置都在 `fix-karpenter-issues.sh` 脚本中自动完成！

---

**文档版本**: 1.0  
**创建时间**: 2025-12-05  
**作者**: jingamz
