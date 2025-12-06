# SQS 权限配置快速参考

## 核心问题快速解答

### Q: 谁发送 Spot 中断事件？
**A: AWS EC2 服务**（不是 Karpenter）

### Q: 访问 SQS 的权限在哪里配置？
**A: Karpenter 控制器的 IAM 策略**（在 `fix-karpenter-issues.sh` 中）

---

## 完整流程图

```
┌──────────────────────────────────────────────────────────────┐
│  步骤 1: AWS EC2 检测 Spot 实例即将中断                       │
│  ├─ 容量不足                                                  │
│  ├─ 价格超出                                                  │
│  └─ 维护需求                                                  │
│                                                               │
│  自动发送事件（提前 2 分钟）                                  │
└────────────────────────┬─────────────────────────────────────┘
                         │
                         ▼
┌──────────────────────────────────────────────────────────────┐
│  步骤 2: EventBridge 接收事件                                 │
│  ├─ 默认事件总线                                              │
│  ├─ 匹配规则: eks-cluster-spot-interruption                  │
│  └─ 事件模式: EC2 Spot Instance Interruption Warning        │
└────────────────────────┬─────────────────────────────────────┘
                         │
                         ▼
┌──────────────────────────────────────────────────────────────┐
│  步骤 3: 发送到 SQS 队列                                      │
│  ├─ 队列名称: eks-cluster                                     │
│  ├─ 需要权限: SQS 队列策略（资源策略）                        │
│  └─ 允许: events.amazonaws.com 发送消息                      │
└────────────────────────┬─────────────────────────────────────┘
                         │
                         ▼
┌──────────────────────────────────────────────────────────────┐
│  步骤 4: Karpenter 读取消息                                   │
│  ├─ 轮询频率: 每 5 秒                                         │
│  ├─ 需要权限: IAM 策略（身份策略）                            │
│  ├─ 权限: sqs:ReceiveMessage, sqs:DeleteMessage             │
│  └─ 通过: IRSA (IAM Roles for Service Accounts)             │
└────────────────────────┬─────────────────────────────────────┘
                         │
                         ▼
┌──────────────────────────────────────────────────────────────┐
│  步骤 5: Karpenter 处理中断                                   │
│  ├─ 标记节点不可调度                                          │
│  ├─ 驱逐 Pod                                                  │
│  ├─ 创建替换节点                                              │
│  └─ 删除 SQS 消息                                             │
└──────────────────────────────────────────────────────────────┘
```

---

## 两种权限配置

### 权限 1: SQS 队列策略（资源策略）

**作用**: 允许 EventBridge 发送消息到队列

**配置位置**: SQS 队列本身

**配置代码**:
```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Principal": {
        "Service": "events.amazonaws.com"  ← EventBridge 服务
      },
      "Action": "sqs:SendMessage",
      "Resource": "arn:aws:sqs:us-east-1:xxx:eks-cluster"
    }
  ]
}
```

**在哪里配置**: `fix-karpenter-issues.sh` 第 50-80 行

**关键点**:
- 这是**队列的策略**
- 允许 AWS **服务**（EventBridge）发送消息
- 不需要指定 IAM 角色或用户

---

### 权限 2: Karpenter IAM 策略（身份策略）

**作用**: 允许 Karpenter 读取和删除消息

**配置位置**: Karpenter 控制器的 IAM 角色

**配置代码**:
```json
{
  "Sid": "AllowSQSAccess",
  "Effect": "Allow",
  "Action": [
    "sqs:GetQueueUrl",       ← 获取队列 URL
    "sqs:GetQueueAttributes", ← 获取队列属性
    "sqs:ReceiveMessage",     ← 读取消息
    "sqs:DeleteMessage"       ← 删除消息
  ],
  "Resource": "arn:aws:sqs:us-east-1:xxx:eks-cluster"
}
```

**在哪里配置**: `fix-karpenter-issues.sh` 第 150-250 行

**关键点**:
- 这是 **IAM 角色的策略**
- 授予 Karpenter **特定操作**的权限
- 通过 IRSA 自动应用到 Pod

---

## 权限应用流程

### EventBridge → SQS（发送消息）

```
EventBridge 尝试发送消息
    ↓
SQS 检查队列策略 ← 权限 1
    ↓
找到: Principal.Service = "events.amazonaws.com" ✓
    ↓
允许 SendMessage
    ↓
消息写入队列成功
```

### Karpenter → SQS（读取消息）

```
Karpenter Pod 启动
    ↓
读取 ServiceAccount Token (IRSA)
    ↓
调用 AWS STS AssumeRoleWithWebIdentity
    ↓
获取 IAM 角色临时凭证
    ↓
使用凭证调用 SQS ReceiveMessage
    ↓
SQS 检查 IAM 策略 ← 权限 2
    ↓
找到: AllowSQSAccess ✓
    ↓
返回消息内容
```

---

## 配置检查清单

### ✅ 已配置（在 fix-karpenter-issues.sh 中）

- [x] 创建 SQS 队列
- [x] 配置队列策略（允许 EventBridge）
- [x] 创建 EventBridge 规则（4 个）
- [x] 添加 SQS 作为规则目标
- [x] 更新 Karpenter IAM 策略（添加 SQS 权限）

### ⚠️ 需要手动操作

- [ ] 重启 Karpenter Pod（刷新 IRSA Token）
- [ ] 启用 interruptionQueue 配置
- [ ] 验证日志无错误

---

## 快速启用指南

如果要启用 SQS 中断处理：

```bash
# 1. 资源已创建，重启 Pod 刷新权限
kubectl rollout restart deployment karpenter -n kube-system

# 2. 等待 Pod 就绪
kubectl rollout status deployment karpenter -n kube-system

# 3. 启用 interruptionQueue
helm upgrade karpenter oci://public.ecr.aws/karpenter/karpenter \
    --version "1.8.0" \
    --namespace kube-system \
    --reuse-values \
    --set settings.interruptionQueue=eks-cluster

# 4. 验证（应该没有 SQS 错误）
kubectl logs -n kube-system -l app.kubernetes.io/name=karpenter --tail=50
```

---

## 故障排查

### 问题：EventBridge 无法发送消息

**症状**: 队列中没有消息

**检查**:
```bash
# 检查队列策略
aws sqs get-queue-attributes \
    --queue-url https://sqs.us-east-1.amazonaws.com/xxx/eks-cluster \
    --attribute-names Policy

# 应该看到允许 events.amazonaws.com 的策略
```

**解决**: 运行 `fix-karpenter-issues.sh` 重新配置

---

### 问题：Karpenter 无法读取消息

**症状**: 日志显示 AccessDenied 或 Unauthorized

**检查**:
```bash
# 检查 IAM 策略
aws iam get-policy-version \
    --policy-arn arn:aws:iam::xxx:policy/KarpenterControllerPolicy-eks-cluster \
    --version-id v2 \
    --query 'PolicyVersion.Document.Statement[?Sid==`AllowSQSAccess`]'

# 应该看到 SQS 权限
```

**解决**: 
1. 确认策略已更新
2. 重启 Karpenter Pod 刷新凭证

---

### 问题：策略已更新但仍报错

**原因**: IRSA Token 缓存（有效期 1 小时）

**解决**:
```bash
# 强制刷新：重启 Pod
kubectl rollout restart deployment karpenter -n kube-system
```

---

## 关键要点

### 1. 事件发送者
✅ **AWS EC2 服务**自动发送  
❌ 不是 Karpenter  
❌ 不需要手动触发  

### 2. 权限配置
✅ **两种策略**都需要配置  
✅ 队列策略：允许 EventBridge 发送  
✅ IAM 策略：允许 Karpenter 读取  

### 3. 配置位置
✅ 所有配置在 `fix-karpenter-issues.sh` 中  
✅ 自动化完成，无需手动操作  
✅ 只需运行脚本即可  

### 4. 启用步骤
1. 运行 `fix-karpenter-issues.sh`（已完成）
2. 重启 Karpenter Pod（刷新权限）
3. 设置 `interruptionQueue=eks-cluster`
4. 验证日志

---

**快速参考版本**: 1.0  
**创建时间**: 2025-12-05  
**作者**: jingamz
