# Karpenter IAM 角色创建时间线

## 概述

`KarpenterNodeRole-eks-cluster` 是在执行 `install-karpenter.sh` 脚本的**步骤 4**中创建的，这发生在安装 Helm Chart **之前**。

---

## 完整的创建时间线

### 安装脚本执行顺序

```
开始执行 install-karpenter.sh
    ↓
步骤 1: 设置环境变量
    ↓
步骤 2: 创建 Karpenter 控制器 IAM 角色
    - 角色名称: eks-cluster-karpenter
    - 用途: Karpenter Pod 使用（通过 IRSA）
    ↓
步骤 3: 附加 IAM 策略到控制器角色
    - 策略名称: KarpenterControllerPolicy-eks-cluster
    - 权限: EC2、IAM、EKS 等操作权限
    ↓
步骤 4: 创建 Karpenter 节点 IAM 角色 ← 这里！
    - 角色名称: KarpenterNodeRole-eks-cluster
    - 用途: EC2 实例使用
    - 时间: 约在脚本开始后 2-3 分钟
    ↓
步骤 5: 更新 aws-auth ConfigMap
    - 备份现有配置
    - 注意: 这一步只是备份，没有实际更新！
    ↓
步骤 6: 标记子网和安全组
    ↓
步骤 7: 安装 Karpenter Helm Chart
    ↓
完成
```

---

## 步骤 4 的详细过程

### 代码位置
在 `install-karpenter.sh` 文件的第 186-220 行左右。

### 执行的操作

#### 1. 创建信任策略文档
```bash
cat > node-trust-policy.json <<EOF
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Principal": {
        "Service": "ec2.amazonaws.com"  # 允许 EC2 服务假设此角色
      },
      "Action": "sts:AssumeRole"
    }
  ]
}
EOF
```

**说明**:
- 这个信任策略允许 EC2 服务假设（assume）这个角色
- 当 EC2 实例启动时，可以使用这个角色的权限
- 这是标准的 EC2 实例角色信任策略

#### 2. 创建 IAM 角色
```bash
aws iam create-role \
    --role-name "KarpenterNodeRole-eks-cluster" \
    --assume-role-policy-document file://node-trust-policy.json
```

**执行时间**: 约 1-2 秒

**返回结果**:
```json
{
    "Role": {
        "Path": "/",
        "RoleName": "KarpenterNodeRole-eks-cluster",
        "RoleId": "AROA46YXEVM5RRUBZLYZT",
        "Arn": "arn:aws:iam::890717383483:role/KarpenterNodeRole-eks-cluster",
        "CreateDate": "2025-12-05T03:59:32+00:00",
        "AssumeRolePolicyDocument": {
            "Version": "2012-10-17",
            "Statement": [
                {
                    "Effect": "Allow",
                    "Principal": {
                        "Service": "ec2.amazonaws.com"
                    },
                    "Action": "sts:AssumeRole"
                }
            ]
        }
    }
}
```

#### 3. 附加 AWS 托管策略
```bash
# 策略 1: EKS Worker Node 基础权限
aws iam attach-role-policy \
    --role-name "KarpenterNodeRole-eks-cluster" \
    --policy-arn "arn:aws:iam::aws:policy/AmazonEKSWorkerNodePolicy"

# 策略 2: VPC CNI 网络插件权限
aws iam attach-role-policy \
    --role-name "KarpenterNodeRole-eks-cluster" \
    --policy-arn "arn:aws:iam::aws:policy/AmazonEKS_CNI_Policy"

# 策略 3: ECR 镜像拉取权限
aws iam attach-role-policy \
    --role-name "KarpenterNodeRole-eks-cluster" \
    --policy-arn "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly"

# 策略 4: SSM Session Manager 权限（用于远程访问）
aws iam attach-role-policy \
    --role-name "KarpenterNodeRole-eks-cluster" \
    --policy-arn "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
```

**执行时间**: 每个策略约 0.5 秒，总共约 2 秒

---

## 角色创建的准确时间

根据我们的安装日志：

```
步骤 4: 创建 Karpenter 节点 IAM 角色
{
    "Role": {
        ...
        "CreateDate": "2025-12-05T03:59:32+00:00",  ← 创建时间
        ...
    }
}
节点 IAM 角色创建成功
```

**准确时间**: **2025-12-05 03:59:32 UTC**（北京时间 11:59:32）

---

## 为什么在这个时间点创建？

### 1. 必须在 Helm 安装之前创建

**原因**:
- Karpenter 控制器需要有权限传递（PassRole）这个角色给 EC2 实例
- 控制器策略中包含了对这个角色的引用：
  ```json
  {
    "Sid": "PassNodeIAMRole",
    "Effect": "Allow",
    "Action": "iam:PassRole",
    "Resource": "arn:aws:iam::xxx:role/KarpenterNodeRole-eks-cluster"
  }
  ```

### 2. 必须在创建 NodeClaim 之前存在

**原因**:
- 当 Karpenter 创建 EC2 实例时，需要指定 IAM 角色
- 如果角色不存在，EC2 实例创建会失败

### 3. 逻辑顺序

```
创建控制器角色
    ↓
创建节点角色 ← 这里
    ↓
安装 Karpenter
    ↓
Karpenter 使用控制器角色
    ↓
Karpenter 创建实例时使用节点角色
```

---

## 角色的使用时机

### 创建时（步骤 4）
```
2025-12-05 03:59:32 UTC - 角色创建
```

### 首次使用时（创建第一个 NodeClaim）
```
2025-12-05 04:09:30 UTC - Karpenter 创建 NodeClaim
2025-12-05 04:09:33 UTC - 启动 EC2 实例
                          ↓
                    使用 KarpenterNodeRole-eks-cluster
                          ↓
                    创建实例配置文件
                          ↓
                    附加到 EC2 实例
```

**时间差**: 约 10 分钟（角色创建后 10 分钟才首次使用）

---

## 角色的完整生命周期

```
┌─────────────────────────────────────────────────────────────┐
│  阶段 1: 创建（install-karpenter.sh 步骤 4）                 │
│  时间: 2025-12-05 03:59:32 UTC                              │
│                                                              │
│  操作:                                                       │
│  1. 创建 IAM 角色                                            │
│  2. 设置信任策略（允许 EC2 假设）                            │
│  3. 附加 4 个 AWS 托管策略                                   │
└─────────────────────┬───────────────────────────────────────┘
                      │
                      │ 等待约 10 分钟
                      │
┌─────────────────────▼───────────────────────────────────────┐
│  阶段 2: 首次使用（创建第一个 NodeClaim）                    │
│  时间: 2025-12-05 04:09:33 UTC                              │
│                                                              │
│  流程:                                                       │
│  1. Karpenter 调用 EC2 RunInstances API                     │
│  2. 指定 IAM 角色: KarpenterNodeRole-eks-cluster            │
│  3. AWS 自动创建实例配置文件                                 │
│  4. 实例配置文件附加到 EC2 实例                              │
│  5. 实例获得角色的临时凭证                                   │
└─────────────────────┬───────────────────────────────────────┘
                      │
                      │
┌─────────────────────▼───────────────────────────────────────┐
│  阶段 3: 认证失败（aws-auth 缺少映射）                       │
│  时间: 2025-12-05 04:09:35 UTC                              │
│                                                              │
│  问题:                                                       │
│  1. kubelet 使用角色凭证连接 API Server                     │
│  2. API Server 查询 aws-auth ConfigMap                      │
│  3. 未找到 KarpenterNodeRole-eks-cluster 映射 ❌            │
│  4. 返回 Unauthorized 错误                                   │
│  5. 节点无法注册                                             │
└─────────────────────┬───────────────────────────────────────┘
                      │
                      │ 等待约 10 分钟（诊断和修复）
                      │
┌─────────────────────▼───────────────────────────────────────┐
│  阶段 4: 修复（更新 aws-auth ConfigMap）                     │
│  时间: 2025-12-05 04:20:00 UTC                              │
│                                                              │
│  操作:                                                       │
│  1. 添加角色映射到 aws-auth ConfigMap                        │
│  2. kubelet 自动重试注册                                     │
│  3. 认证成功 ✓                                               │
│  4. 节点注册到集群                                           │
└─────────────────────┬───────────────────────────────────────┘
                      │
                      │
┌─────────────────────▼───────────────────────────────────────┐
│  阶段 5: 正常运行                                            │
│  时间: 2025-12-05 04:20:30 UTC 至今                         │
│                                                              │
│  状态:                                                       │
│  - 角色正常工作                                              │
│  - 新创建的节点可以成功注册                                  │
│  - Pod 可以正常调度和运行                                    │
└─────────────────────────────────────────────────────────────┘
```

---

## 关键时间点总结

| 时间 | 事件 | 说明 |
|------|------|------|
| 03:59:32 | 角色创建 | install-karpenter.sh 步骤 4 |
| 04:09:30 | 首次使用 | Karpenter 创建第一个 NodeClaim |
| 04:09:33 | 实例启动 | EC2 实例使用此角色启动 |
| 04:09:35 | 认证失败 | aws-auth 缺少映射 |
| 04:20:00 | 问题修复 | 更新 aws-auth ConfigMap |
| 04:20:30 | 认证成功 | 节点成功注册到集群 |

---

## 为什么步骤 5 没有更新 aws-auth？

### 脚本中的步骤 5

```bash
# 5. 更新 aws-auth ConfigMap
echo -e "\n${YELLOW}步骤 5: 更新 aws-auth ConfigMap${NC}"
kubectl get configmap aws-auth -n kube-system -o yaml > aws-auth-backup.yaml
echo "已备份 aws-auth ConfigMap 到 aws-auth-backup.yaml"
```

**问题**: 这一步只是**备份**，没有实际更新！

### 为什么没有自动更新？

**原因 1: 安全考虑**
- aws-auth ConfigMap 是集群的关键配置
- 错误的修改可能导致所有节点无法访问
- 需要管理员手动审查和确认

**原因 2: 环境差异**
- 不同集群的 aws-auth 配置可能不同
- 可能已有其他节点组或用户映射
- 自动修改可能覆盖现有配置

**原因 3: 脚本的局限性**
- 初始版本的脚本没有包含自动更新逻辑
- 这是一个常见的遗漏步骤
- 应该在脚本中添加自动更新功能

### 改进建议

在 `install-karpenter.sh` 的步骤 5 中应该添加：

```bash
# 5. 更新 aws-auth ConfigMap
echo -e "\n${YELLOW}步骤 5: 更新 aws-auth ConfigMap${NC}"

# 备份当前配置
kubectl get configmap aws-auth -n kube-system -o yaml > aws-auth-backup.yaml
echo "已备份 aws-auth ConfigMap"

# 检查是否已存在 Karpenter 角色
if kubectl get configmap aws-auth -n kube-system -o json | \
   jq -r '.data.mapRoles' | \
   grep -q "KarpenterNodeRole-${CLUSTER_NAME}"; then
    echo "Karpenter 节点角色已存在于 aws-auth 中"
else
    echo "添加 Karpenter 节点角色到 aws-auth..."
    
    # 获取当前 mapRoles
    CURRENT_MAP_ROLES=$(kubectl get configmap aws-auth -n kube-system -o json | jq -r '.data.mapRoles')
    
    # 添加新角色
    NEW_MAP_ROLES=$(echo "$CURRENT_MAP_ROLES" | jq ". + [{
        \"rolearn\": \"arn:aws:iam::${AWS_ACCOUNT_ID}:role/KarpenterNodeRole-${CLUSTER_NAME}\",
        \"username\": \"system:node:{{EC2PrivateDNSName}}\",
        \"groups\": [\"system:bootstrappers\", \"system:nodes\"]
    }]")
    
    # 更新 ConfigMap
    kubectl patch configmap aws-auth -n kube-system --type json \
        -p="[{\"op\": \"replace\", \"path\": \"/data/mapRoles\", \"value\": \"${NEW_MAP_ROLES}\"}]"
    
    echo "aws-auth ConfigMap 更新成功"
fi
```

---

## 总结

### 角色创建时间
**2025-12-05 03:59:32 UTC**，在 `install-karpenter.sh` 脚本的**步骤 4**中创建。

### 创建顺序
1. 控制器角色（步骤 2）
2. 控制器策略（步骤 3）
3. **节点角色（步骤 4）** ← 这里
4. 备份 aws-auth（步骤 5，但没有更新）
5. 标记资源（步骤 6）
6. 安装 Helm（步骤 7）

### 关键问题
- 角色创建成功 ✓
- 但 aws-auth 没有自动更新 ❌
- 导致节点无法注册
- 需要手动修复

### 经验教训
安装脚本应该在步骤 5 中自动更新 aws-auth ConfigMap，避免手动操作的遗漏。

---

**文档版本**: 1.0  
**创建时间**: 2025-12-05  
**作者**: jingamz
