# Karpenter 故障排查流程图

## 节点注册失败排查流程

```
                    开始
                     │
                     ▼
        ┌────────────────────────┐
        │  Pod 是否 Pending？     │
        └────────┬───────────────┘
                 │
         ┌───────┴───────┐
         │ 是            │ 否
         ▼               ▼
    继续排查          正常运行
         │
         ▼
┌─────────────────────────────────┐
│ 检查 Karpenter Pod 状态          │
│ kubectl get pods -n kube-system │
│   -l app.kubernetes.io/name=    │
│      karpenter                  │
└────────┬────────────────────────┘
         │
    ┌────┴────┐
    │ Running?│
    └────┬────┘
         │
    ┌────┴────┐
    │ 是      │ 否
    ▼         ▼
 继续排查   修复 Karpenter
    │       (见 Feature Gates 问题)
    ▼
┌─────────────────────────────────┐
│ 检查 NodeClaim 状态              │
│ kubectl get nodeclaim           │
└────────┬────────────────────────┘
         │
    ┌────┴────┐
    │ 存在？   │
    └────┬────┘
         │
    ┌────┴────┐
    │ 是      │ 否
    ▼         ▼
 继续排查   检查 NodePool 配置
    │       检查 Karpenter 日志
    │
    ▼
┌─────────────────────────────────┐
│ 检查 NodeClaim 详情              │
│ kubectl describe nodeclaim      │
│   <nodeclaim-name>              │
└────────┬────────────────────────┘
         │
         ▼
┌─────────────────────────────────┐
│ 检查 Conditions:                │
│ - Launched: True?               │
│ - Registered: ?                 │
└────────┬────────────────────────┘
         │
    ┌────┴────────────┐
    │ Launched=True?  │
    └────┬────────────┘
         │
    ┌────┴────┐
    │ 是      │ 否
    ▼         ▼
 继续排查   EC2 实例创建失败
    │       - 检查 IAM 权限
    │       - 检查子网/安全组标签
    │       - 检查 EC2 配额
    │
    ▼
┌─────────────────────────────────┐
│ Registered 状态？                │
└────────┬────────────────────────┘
         │
    ┌────┴────────────┐
    │                 │
    ▼                 ▼
 True              Unknown
 (正常)            (问题！)
    │                 │
    ▼                 ▼
 检查为什么      ┌─────────────────────┐
 Pod 仍 Pending  │ 节点注册失败！       │
                 │ Message:            │
                 │ "Node not registered│
                 │  with cluster"      │
                 └─────────┬───────────┘
                           │
                           ▼
                 ┌─────────────────────┐
                 │ 检查 EC2 实例状态    │
                 │ aws ec2 describe-   │
                 │   instances         │
                 └─────────┬───────────┘
                           │
                      ┌────┴────┐
                      │ Running?│
                      └────┬────┘
                           │
                      ┌────┴────┐
                      │ 是      │ 否
                      ▼         ▼
                  继续排查   实例启动失败
                      │       - 检查 AMI
                      │       - 检查用户数据
                      │       - 检查网络
                      │
                      ▼
            ┌─────────────────────────┐
            │ 检查实例日志             │
            │ (SSM Session Manager)   │
            │ sudo journalctl -u      │
            │   kubelet -n 100        │
            └─────────┬───────────────┘
                      │
                      ▼
            ┌─────────────────────────┐
            │ 查找错误信息             │
            └─────────┬───────────────┘
                      │
         ┌────────────┴────────────┐
         │                         │
         ▼                         ▼
    "Unauthorized"            其他错误
         │                         │
         ▼                         ▼
    aws-auth 问题            根据错误排查
         │
         ▼
┌─────────────────────────────────┐
│ 检查 aws-auth ConfigMap         │
│ kubectl get configmap           │
│   aws-auth -n kube-system       │
│   -o yaml                       │
└─────────┬───────────────────────┘
          │
          ▼
┌─────────────────────────────────┐
│ 检查 mapRoles 中是否包含：       │
│ KarpenterNodeRole-eks-cluster   │
└─────────┬───────────────────────┘
          │
     ┌────┴────┐
     │ 包含？   │
     └────┬────┘
          │
     ┌────┴────┐
     │ 是      │ 否
     ▼         ▼
  其他问题   ┌─────────────────────┐
             │ 问题找到！           │
             │ 缺少 IAM 角色映射    │
             └─────────┬───────────┘
                       │
                       ▼
             ┌─────────────────────┐
             │ 修复：更新 aws-auth  │
             │ kubectl patch        │
             │   configmap aws-auth │
             └─────────┬───────────┘
                       │
                       ▼
             ┌─────────────────────┐
             │ 等待 30 秒           │
             │ kubelet 自动重试     │
             └─────────┬───────────┘
                       │
                       ▼
             ┌─────────────────────┐
             │ 验证节点注册         │
             │ kubectl get nodes    │
             └─────────┬───────────┘
                       │
                  ┌────┴────┐
                  │ 出现？   │
                  └────┬────┘
                       │
                  ┌────┴────┐
                  │ 是      │ 否
                  ▼         ▼
              ┌────────┐  继续等待
              │ 成功！  │  或检查日志
              └────────┘
                  │
                  ▼
          ┌──────────────────┐
          │ 等待节点 Ready    │
          │ kubectl wait      │
          │   --for=condition │
          │   =Ready node/... │
          └──────┬───────────┘
                 │
                 ▼
          ┌──────────────────┐
          │ 验证 Pod 调度     │
          │ kubectl get pods  │
          │   -o wide         │
          └──────┬───────────┘
                 │
                 ▼
          ┌──────────────────┐
          │ 问题解决！        │
          │ Pod Running      │
          └──────────────────┘
```

## 快速诊断决策树

```
Pod Pending?
│
├─ 是 → NodeClaim 存在?
│       │
│       ├─ 是 → NodeClaim Launched=True?
│       │       │
│       │       ├─ 是 → NodeClaim Registered=Unknown?
│       │       │       │
│       │       │       ├─ 是 → 检查 aws-auth ConfigMap
│       │       │       │       │
│       │       │       │       └─ 缺少角色? → 更新 aws-auth ✓
│       │       │       │
│       │       │       └─ 否 → 检查其他问题
│       │       │
│       │       └─ 否 → 检查 EC2 实例创建
│       │               - IAM 权限
│       │               - 子网/安全组
│       │               - EC2 配额
│       │
│       └─ 否 → 检查 Karpenter
│               - Pod 状态
│               - 日志
│               - NodePool 配置
│
└─ 否 → 正常运行
```

## 常见错误和解决方案速查表

| 症状 | 可能原因 | 检查命令 | 解决方案 |
|------|---------|---------|---------|
| Pod 一直 Pending | 没有可用节点 | `kubectl describe pod` | 检查 Karpenter 是否运行 |
| NodeClaim Unknown | 节点未注册 | `kubectl describe nodeclaim` | 检查 aws-auth ConfigMap |
| Karpenter Pod CrashLoopBackOff | Feature Gates 错误 | `kubectl logs -n kube-system` | 设置 `featureGates.staticCapacity=false` |
| 节点未出现 | aws-auth 缺少映射 | `kubectl get configmap aws-auth` | 添加 Karpenter 节点角色 |
| kubelet Unauthorized | IAM 角色未映射 | 查看实例日志 | 更新 aws-auth ConfigMap |
| EC2 实例未启动 | IAM 权限不足 | `kubectl logs karpenter` | 检查控制器 IAM 策略 |
| 子网未找到 | 标签缺失 | `aws ec2 describe-subnets` | 添加 `karpenter.sh/discovery` 标签 |

## 诊断命令速查

### 1. 检查 Karpenter 状态
```bash
# Pod 状态
kubectl get pods -n kube-system -l app.kubernetes.io/name=karpenter

# 日志
kubectl logs -n kube-system -l app.kubernetes.io/name=karpenter --tail=50

# Deployment
kubectl get deployment karpenter -n kube-system
```

### 2. 检查 NodePool 和 NodeClaim
```bash
# NodePool
kubectl get nodepool
kubectl describe nodepool default

# NodeClaim
kubectl get nodeclaim
kubectl describe nodeclaim <name>

# EC2NodeClass
kubectl get ec2nodeclass
kubectl describe ec2nodeclass default
```

### 3. 检查节点和 Pod
```bash
# 节点
kubectl get nodes
kubectl describe node <node-name>

# Pod
kubectl get pods -A -o wide
kubectl describe pod <pod-name>
```

### 4. 检查 aws-auth
```bash
# 查看完整配置
kubectl get configmap aws-auth -n kube-system -o yaml

# 检查是否包含 Karpenter 角色
kubectl get configmap aws-auth -n kube-system -o json | \
  jq -r '.data.mapRoles' | \
  grep KarpenterNodeRole
```

### 5. 检查 AWS 资源
```bash
# EC2 实例
aws ec2 describe-instances \
  --filters "Name=tag:karpenter.sh/nodepool,Values=default" \
  --query 'Reservations[*].Instances[*].[InstanceId,State.Name,PrivateDnsName]'

# 子网标签
aws ec2 describe-subnets \
  --filters "Name=tag:karpenter.sh/discovery,Values=eks-cluster"

# 安全组标签
aws ec2 describe-security-groups \
  --filters "Name=tag:karpenter.sh/discovery,Values=eks-cluster"

# IAM 角色
aws iam get-role --role-name KarpenterNodeRole-eks-cluster
```

### 6. 连接到实例排查
```bash
# 使用 SSM Session Manager
aws ssm start-session --target <instance-id>

# 在实例上执行
sudo journalctl -u kubelet -n 100
sudo systemctl status kubelet
cat /var/log/cloud-init-output.log
```

---

**提示**: 保存此流程图作为快速参考，在遇到问题时按照流程逐步排查。
