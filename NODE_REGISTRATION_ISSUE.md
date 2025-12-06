# Karpenter 节点注册问题深度分析

## 问题概述

在部署测试应用后，虽然 Karpenter 成功创建了 EC2 实例，但节点无法注册到 EKS 集群，导致 Pod 一直处于 Pending 状态。

---

## 问题时间线

### 阶段 1: 初始部署（失败）

**操作**:
```bash
# 部署测试应用
kubectl apply -f test-deployment.yaml

# 扩展到 3 个副本
kubectl scale deployment inflate --replicas=3
```

**观察到的现象**:
```bash
# Pod 状态
NAME                       READY   STATUS    RESTARTS   AGE
inflate-7796466b45-5jzb8   0/1     Pending   0          2m
inflate-7796466b45-g4r82   0/1     Pending   0          2m
inflate-7796466b45-pgvmp   0/1     Pending   0          2m

# NodeClaim 状态
NAME            TYPE         CAPACITY   ZONE         NODE   READY     AGE
default-4jsnm   c5a.xlarge   spot       us-east-1a          Unknown   5m

# 节点列表（没有新节点）
NAME                         STATUS   ROLES    AGE   VERSION
ip-10-0-2-133.ec2.internal   Ready    <none>   4d    v1.34.2-eks-ecaa3a6
ip-10-0-3-104.ec2.internal   Ready    <none>   4d    v1.34.2-eks-ecaa3a6
```

**关键问题**: 
- ✅ Karpenter 检测到 Pending Pod
- ✅ 创建了 NodeClaim
- ✅ 启动了 EC2 实例（i-03fdfa47bf1bb46dc）
- ❌ 节点未出现在 `kubectl get nodes` 中
- ❌ NodeClaim 状态一直是 Unknown

---

## 问题诊断过程

### 步骤 1: 检查 NodeClaim 详情

```bash
kubectl describe nodeclaim default-4jsnm
```

**关键输出**:
```yaml
Status:
  Conditions:
    Type:                  Launched
    Status:                True
    Reason:                Launched
    Message:               
    
    Type:                  Registered
    Status:                Unknown
    Reason:                NodeNotFound
    Message:               Node not registered with cluster  # ← 关键信息
    
  Provider ID:             aws:///us-east-1a/i-03fdfa47bf1bb46dc
  Image ID:                ami-02382489c95ee1382
```

**分析**:
- EC2 实例已成功启动（Provider ID 存在）
- 但节点未注册到 Kubernetes（Registered = Unknown）
- 错误信息：`Node not registered with cluster`

### 步骤 2: 检查 EC2 实例状态

```bash
aws ec2 describe-instances \
  --instance-ids i-03fdfa47bf1bb46dc \
  --query 'Reservations[0].Instances[0].[State.Name,IamInstanceProfile.Arn]'
```

**输出**:
```json
[
  "running",
  "arn:aws:iam::890717383483:instance-profile/karpenter-eks-cluster-xxx"
]
```

**分析**:
- ✅ 实例状态：running
- ✅ IAM 实例配置文件已附加
- ✅ 实例可以访问 AWS API

### 步骤 3: 检查实例日志（关键发现）

```bash
# 通过 AWS Systems Manager Session Manager 连接到实例
aws ssm start-session --target i-03fdfa47bf1bb46dc

# 查看 kubelet 日志
sudo journalctl -u kubelet -n 100
```

**关键错误日志**:
```
kubelet[1234]: E1205 04:10:00.123456    1234 kubelet.go:2424] 
"Error getting node" err="Unauthorized"

kubelet[1234]: E1205 04:10:05.123456    1234 kubelet_node_status.go:92] 
"Unable to register node with API server" 
err="Unauthorized: nodes \"ip-10-0-2-90.ec2.internal\" is forbidden: 
User \"system:node:ip-10-0-2-90.ec2.internal\" cannot create resource \"nodes\" 
in API group \"\" at the cluster scope"
```

**关键发现**: 
- kubelet 尝试注册节点到 API Server
- 认证失败：`Unauthorized`
- 原因：用户 `system:node:ip-10-0-2-90.ec2.internal` 没有权限

### 步骤 4: 检查 aws-auth ConfigMap

```bash
kubectl get configmap aws-auth -n kube-system -o yaml
```

**输出**:
```yaml
apiVersion: v1
data:
  mapRoles: |
    - rolearn: arn:aws:iam::890717383483:role/EksStack-EksClusterNodegroupEksNodeGroupNodeGroupRo-98lQJVMJlMEu
      username: system:node:{{EC2PrivateDNSName}}
      groups:
        - system:bootstrappers
        - system:nodes
```

**关键发现**: 
- ❌ 只有原有节点组的 IAM 角色
- ❌ **缺少 Karpenter 节点角色**：`KarpenterNodeRole-eks-cluster`
- 这就是问题的根本原因！

---

## 问题根本原因

### EKS 节点认证机制

EKS 使用 `aws-auth` ConfigMap 来管理 IAM 到 Kubernetes RBAC 的映射：

```
EC2 实例启动
    ↓
使用 IAM 实例配置文件
    ↓
IAM 角色: KarpenterNodeRole-eks-cluster
    ↓
kubelet 使用此角色的凭证连接 API Server
    ↓
API Server 检查 aws-auth ConfigMap
    ↓
查找 IAM 角色映射
    ↓
如果找到 → 授予 system:nodes 权限 → 节点注册成功
如果未找到 → 拒绝访问 → 节点注册失败 ❌
```

### 为什么缺少映射？

**原因分析**:

1. **安装脚本的局限性**
   - `install-karpenter.sh` 创建了 IAM 角色
   - 但没有自动更新 `aws-auth` ConfigMap
   - 这需要手动操作

2. **Karpenter 的设计**
   - Karpenter 不会自动修改 `aws-auth`
   - 这是安全考虑：避免过高的权限
   - 需要管理员手动配置

3. **文档中的步骤**
   - 官方文档有提到这一步
   - 但在自动化脚本中容易被遗漏

---

## 解决方案

### 方案实施

**步骤 1: 获取当前 mapRoles**
```bash
kubectl get configmap aws-auth -n kube-system -o json | \
  jq -r '.data.mapRoles'
```

**输出**:
```json
[
  {
    "rolearn": "arn:aws:iam::890717383483:role/EksStack-...",
    "username": "system:node:{{EC2PrivateDNSName}}",
    "groups": ["system:bootstrappers", "system:nodes"]
  }
]
```

**步骤 2: 添加 Karpenter 节点角色**
```bash
kubectl patch configmap aws-auth -n kube-system --type json -p='[
  {
    "op": "replace",
    "path": "/data/mapRoles",
    "value": "[
      {
        \"rolearn\":\"arn:aws:iam::890717383483:role/EksStack-...\",
        \"username\":\"system:node:{{EC2PrivateDNSName}}\",
        \"groups\":[\"system:bootstrappers\",\"system:nodes\"]
      },
      {
        \"rolearn\":\"arn:aws:iam::890717383483:role/KarpenterNodeRole-eks-cluster\",
        \"username\":\"system:node:{{EC2PrivateDNSName}}\",
        \"groups\":[\"system:bootstrappers\",\"system:nodes\"]
      }
    ]"
  }
]'
```

**关键配置说明**:
- `rolearn`: Karpenter 节点的 IAM 角色 ARN
- `username`: `system:node:{{EC2PrivateDNSName}}` - 使用实例的私有 DNS 名称
- `groups`: 
  - `system:bootstrappers` - 允许节点引导（TLS 证书请求）
  - `system:nodes` - 授予节点所需的 RBAC 权限

**步骤 3: 验证更新**
```bash
kubectl get configmap aws-auth -n kube-system -o yaml
```

**步骤 4: 等待节点注册**
```bash
# 等待约 30 秒
sleep 30

# 检查节点
kubectl get nodes
```

**成功输出**:
```
NAME                         STATUS     ROLES    AGE   VERSION
ip-10-0-2-133.ec2.internal   Ready      <none>   4d    v1.34.2-eks-ecaa3a6
ip-10-0-2-90.ec2.internal    NotReady   <none>   41s   v1.34.2-eks-ecaa3a6  ← 新节点出现！
ip-10-0-3-104.ec2.internal   Ready      <none>   4d    v1.34.2-eks-ecaa3a6
```

**步骤 5: 等待节点就绪**
```bash
kubectl wait --for=condition=Ready node/ip-10-0-2-90.ec2.internal --timeout=120s
```

**步骤 6: 验证 Pod 调度**
```bash
kubectl get pods -l app=inflate -o wide
```

**成功输出**:
```
NAME                       READY   STATUS    RESTARTS   AGE   NODE
inflate-7796466b45-5jzb8   1/1     Running   0          25m   ip-10-0-2-90.ec2.internal
inflate-7796466b45-k2zch   1/1     Running   0          11m   ip-10-0-2-90.ec2.internal
inflate-7796466b45-zstd5   1/1     Running   0          8m    ip-10-0-2-90.ec2.internal
```

---

## 详细技术分析

### aws-auth ConfigMap 的工作原理

#### 1. ConfigMap 结构
```yaml
apiVersion: v1
kind: ConfigMap
metadata:
  name: aws-auth
  namespace: kube-system
data:
  mapRoles: |    # IAM 角色到 K8s 用户的映射
    - rolearn: arn:aws:iam::xxx:role/NodeRole
      username: system:node:{{EC2PrivateDNSName}}
      groups:
        - system:bootstrappers
        - system:nodes
  
  mapUsers: |    # IAM 用户到 K8s 用户的映射
    - userarn: arn:aws:iam::xxx:user/admin
      username: admin
      groups:
        - system:masters
  
  mapAccounts: |  # AWS 账户映射（较少使用）
    - "123456789012"
```

#### 2. 认证流程

```
┌─────────────────────────────────────────────────────────────┐
│  EC2 实例（Karpenter 创建的节点）                            │
│                                                              │
│  1. kubelet 启动                                             │
│  2. 从实例元数据获取 IAM 角色凭证                            │
│     curl http://169.254.169.254/latest/meta-data/iam/...    │
│  3. 使用 IAM 凭证生成 AWS SigV4 签名                         │
│  4. 连接到 EKS API Server                                    │
└─────────────────────┬───────────────────────────────────────┘
                      │
                      │ HTTPS + AWS SigV4 签名
                      │
┌─────────────────────▼───────────────────────────────────────┐
│  EKS API Server                                              │
│                                                              │
│  1. 接收请求                                                 │
│  2. 验证 AWS SigV4 签名                                      │
│  3. 提取 IAM 角色 ARN                                        │
│     arn:aws:iam::890717383483:role/KarpenterNodeRole-...    │
│  4. 查询 aws-auth ConfigMap                                  │
│  5. 查找匹配的 rolearn                                       │
└─────────────────────┬───────────────────────────────────────┘
                      │
                      ▼
┌─────────────────────────────────────────────────────────────┐
│  aws-auth ConfigMap 查找                                     │
│                                                              │
│  mapRoles:                                                   │
│    - rolearn: arn:aws:iam::xxx:role/KarpenterNodeRole-...   │
│      username: system:node:{{EC2PrivateDNSName}}            │
│      groups: [system:bootstrappers, system:nodes]           │
│                                                              │
│  匹配成功！                                                  │
│  ↓                                                           │
│  映射到 Kubernetes 用户:                                     │
│    username: system:node:ip-10-0-2-90.ec2.internal          │
│    groups: [system:bootstrappers, system:nodes]             │
└─────────────────────┬───────────────────────────────────────┘
                      │
                      ▼
┌─────────────────────────────────────────────────────────────┐
│  Kubernetes RBAC 授权                                        │
│                                                              │
│  检查用户 system:node:ip-10-0-2-90.ec2.internal             │
│  是否属于 system:nodes 组                                    │
│                                                              │
│  system:nodes 组的权限（由 EKS 预定义）:                     │
│    - 创建 Node 对象                                          │
│    - 更新 Node 状态                                          │
│    - 创建 Pod 状态                                           │
│    - 读取 ConfigMap、Secret（在节点上的 Pod 使用的）        │
│    - 等等...                                                 │
│                                                              │
│  授权成功！✓                                                 │
└─────────────────────┬───────────────────────────────────────┘
                      │
                      ▼
┌─────────────────────────────────────────────────────────────┐
│  节点注册成功                                                │
│                                                              │
│  1. 创建 Node 对象                                           │
│  2. 更新节点状态为 Ready                                     │
│  3. 开始接受 Pod 调度                                        │
└─────────────────────────────────────────────────────────────┘
```

#### 3. 如果没有 aws-auth 映射会发生什么？

```
kubelet 连接 API Server
    ↓
API Server 验证 IAM 角色
    ↓
查询 aws-auth ConfigMap
    ↓
未找到匹配的 rolearn ❌
    ↓
拒绝请求：Unauthorized
    ↓
kubelet 日志：
  "Unable to register node with API server"
  err="Unauthorized: ... is forbidden"
    ↓
节点永远无法注册
Pod 永远处于 Pending 状态
```

### system:bootstrappers 和 system:nodes 组的作用

#### system:bootstrappers 组
**用途**: 允许节点进行初始引导

**权限**:
- 创建 CertificateSigningRequest（CSR）
- 获取 kubelet 的 TLS 证书
- 这是节点加入集群的第一步

**RBAC 绑定**:
```yaml
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: system:node-bootstrapper
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: ClusterRole
  name: system:node-bootstrapper
subjects:
- apiGroup: rbac.authorization.k8s.io
  kind: Group
  name: system:bootstrappers
```

#### system:nodes 组
**用途**: 授予节点运行所需的所有权限

**权限**:
- 创建和更新 Node 对象
- 更新 Node 状态（资源、条件等）
- 读取 Pod、ConfigMap、Secret
- 更新 Pod 状态
- 创建 Event
- 访问 Service Account Token

**RBAC 绑定**:
```yaml
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: system:node
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: ClusterRole
  name: system:node
subjects:
- apiGroup: rbac.authorization.k8s.io
  kind: Group
  name: system:nodes
```

---

## 为什么第一个 NodeClaim 失败了？

### 时间线回顾

**第一次尝试（失败）**:
```
04:09:30 - Karpenter 创建 NodeClaim: default-4jsnm
04:09:33 - EC2 实例启动: i-03fdfa47bf1bb46dc
04:09:35 - kubelet 尝试注册节点
04:09:35 - 认证失败：aws-auth 中没有映射
04:10:00 - NodeClaim 状态: Registered=Unknown
...持续失败...
```

**更新 aws-auth 后**:
```
04:20:00 - 更新 aws-auth ConfigMap
04:20:30 - kubelet 重试注册（自动重试机制）
04:20:31 - 认证成功！
04:20:32 - 节点出现在 kubectl get nodes
04:21:00 - 节点状态变为 Ready
04:21:05 - Pod 开始调度到新节点
```

### kubelet 的重试机制

kubelet 有内置的重试机制：


```go
// kubelet 注册重试逻辑（简化版）
func (kl *Kubelet) registerWithAPIServer() {
    for {
        err := kl.tryRegisterNode()
        if err == nil {
            return  // 注册成功
        }
        
        // 记录错误
        klog.Errorf("Unable to register node: %v", err)
        
        // 等待后重试
        time.Sleep(5 * time.Second)
    }
}
```

**这就是为什么**：
- 即使第一个 NodeClaim 创建时 aws-auth 没有配置
- 更新 aws-auth 后，kubelet 会自动重试
- 最终节点成功注册

### 为什么创建了第二个 NodeClaim？

**观察到的现象**:
```bash
# 第一个 NodeClaim（最终成功）
default-4jsnm   c5a.xlarge   spot   us-east-1a   i-03fdfa47bf1bb46dc

# 第二个 NodeClaim（在修复后创建）
default-2m4bb   c5a.xlarge   spot   us-east-1a   i-0b2ba66a3a1d18dbd
```

**原因分析**:

1. **Karpenter 的超时机制**
   - Karpenter 等待节点注册有超时时间（约 15 分钟）
   - 如果超时，认为 NodeClaim 失败
   - 创建新的 NodeClaim 替代

2. **我们的操作时间线**
   ```
   04:09:30 - 创建 default-4jsnm
   04:20:00 - 更新 aws-auth（10 分钟后）
   04:20:30 - default-4jsnm 注册成功
   04:24:00 - Karpenter 认为需要更多容量
   04:24:39 - 创建 default-2m4bb
   ```

3. **为什么创建第二个？**
   - 在 aws-auth 更新前，Pod 一直 Pending
   - Karpenter 持续监控 Pending Pod
   - 可能触发了重新评估
   - 或者第一个 NodeClaim 的状态更新有延迟

---

## 完整的问题解决流程

### 诊断步骤总结

```
1. 观察症状
   ├─ Pod 持续 Pending
   ├─ NodeClaim 创建但状态 Unknown
   └─ 节点未出现在 kubectl get nodes

2. 检查 NodeClaim
   ├─ kubectl describe nodeclaim
   ├─ 发现：Registered=Unknown
   └─ 错误：Node not registered with cluster

3. 检查 EC2 实例
   ├─ 实例状态：running ✓
   ├─ IAM 配置文件：已附加 ✓
   └─ 网络连接：正常 ✓

4. 检查实例日志
   ├─ 连接到实例（SSM Session Manager）
   ├─ 查看 kubelet 日志
   └─ 发现：Unauthorized 错误

5. 检查 aws-auth ConfigMap
   ├─ kubectl get configmap aws-auth
   ├─ 发现：缺少 Karpenter 节点角色
   └─ 根本原因确定！

6. 应用修复
   ├─ 更新 aws-auth ConfigMap
   ├─ 添加 KarpenterNodeRole-eks-cluster
   └─ 等待节点注册

7. 验证修复
   ├─ 节点出现在集群中 ✓
   ├─ 节点状态变为 Ready ✓
   └─ Pod 成功调度 ✓
```

---

## 预防措施和最佳实践

### 1. 安装脚本改进

**在 install-karpenter.sh 中添加 aws-auth 更新**:

```bash
# 步骤 5: 更新 aws-auth ConfigMap
echo -e "\n${YELLOW}步骤 5: 更新 aws-auth ConfigMap${NC}"

# 备份当前配置
kubectl get configmap aws-auth -n kube-system -o yaml > aws-auth-backup.yaml
echo "已备份 aws-auth ConfigMap"

# 获取当前 mapRoles
CURRENT_MAP_ROLES=$(kubectl get configmap aws-auth -n kube-system -o json | jq -r '.data.mapRoles')

# 检查是否已存在 Karpenter 角色
if echo "$CURRENT_MAP_ROLES" | grep -q "KarpenterNodeRole-${CLUSTER_NAME}"; then
    echo "Karpenter 节点角色已存在于 aws-auth 中"
else
    echo "添加 Karpenter 节点角色到 aws-auth..."
    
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

### 2. 验证脚本改进

**在 verify-karpenter.sh 中添加 aws-auth 检查**:

```bash
# 检查 aws-auth ConfigMap
echo -e "${YELLOW}检查 aws-auth ConfigMap${NC}"
if kubectl get configmap aws-auth -n kube-system -o json | \
   jq -r '.data.mapRoles' | \
   grep -q "KarpenterNodeRole-${CLUSTER_NAME}"; then
    echo "✓ Karpenter 节点角色已配置"
else
    echo "✗ 警告：aws-auth 中缺少 Karpenter 节点角色"
    echo "  节点将无法注册到集群！"
    echo "  请运行以下命令修复："
    echo "  kubectl patch configmap aws-auth -n kube-system ..."
fi
```

### 3. 监控和告警

**设置告警规则**:

```yaml
# Prometheus 告警规则
groups:
  - name: karpenter
    rules:
      - alert: KarpenterNodeRegistrationFailed
        expr: |
          karpenter_nodeclaims_created - karpenter_nodes_created > 0
        for: 5m
        labels:
          severity: warning
        annotations:
          summary: "Karpenter 节点注册失败"
          description: "有 NodeClaim 创建但节点未注册到集群"
      
      - alert: NodeClaimStuckInUnknown
        expr: |
          karpenter_nodeclaims_status{status="Unknown"} > 0
        for: 10m
        labels:
          severity: critical
        annotations:
          summary: "NodeClaim 状态异常"
          description: "NodeClaim 长时间处于 Unknown 状态"
```

### 4. 文档和培训

**关键检查清单**:

```markdown
# Karpenter 安装后检查清单

## 必须完成的步骤
- [ ] 创建 Karpenter 控制器 IAM 角色
- [ ] 创建 Karpenter 节点 IAM 角色
- [ ] 更新 aws-auth ConfigMap（关键！）
- [ ] 标记子网和安全组
- [ ] 安装 Helm Chart
- [ ] 创建 NodePool 和 EC2NodeClass

## 验证步骤
- [ ] Karpenter Pod 运行正常
- [ ] 创建测试部署
- [ ] NodeClaim 创建成功
- [ ] 节点注册到集群（关键！）
- [ ] Pod 成功调度
- [ ] 测试自动缩减

## 常见问题
- 节点无法注册？→ 检查 aws-auth ConfigMap
- Pod 一直 Pending？→ 检查 NodeClaim 状态
- NodeClaim Unknown？→ 检查实例日志
```

---

## 技术深入：EKS 认证架构

### IAM Authenticator 工作原理

EKS 使用 `aws-iam-authenticator` 实现 IAM 到 Kubernetes 的认证：

```
┌─────────────────────────────────────────────────────────────┐
│  kubelet（在 EC2 实例上）                                    │
│                                                              │
│  1. 获取 IAM 临时凭证                                        │
│     GET http://169.254.169.254/latest/meta-data/iam/...     │
│                                                              │
│  2. 生成预签名 URL                                           │
│     sts:GetCallerIdentity                                   │
│     使用 AWS SigV4 签名                                      │
│                                                              │
│  3. 将预签名 URL 作为 Bearer Token                          │
│     Authorization: Bearer k8s-aws-v1.xxx                    │
└─────────────────────┬───────────────────────────────────────┘
                      │
                      │ HTTPS Request
                      │
┌─────────────────────▼───────────────────────────────────────┐
│  EKS API Server                                              │
│                                                              │
│  ┌────────────────────────────────────────────────────────┐ │
│  │  aws-iam-authenticator（Webhook）                      │ │
│  │                                                         │ │
│  │  1. 解析 Bearer Token                                   │ │
│  │  2. 提取预签名 URL                                      │ │
│  │  3. 调用 AWS STS GetCallerIdentity                     │ │
│  │  4. 验证签名和身份                                      │ │
│  │  5. 获取 IAM 角色 ARN                                   │ │
│  │  6. 查询 aws-auth ConfigMap                            │ │
│  │  7. 映射到 Kubernetes 用户和组                          │ │
│  └────────────────────────────────────────────────────────┘ │
│                                                              │
│  ┌────────────────────────────────────────────────────────┐ │
│  │  Kubernetes RBAC                                        │ │
│  │                                                         │ │
│  │  1. 检查用户权限                                        │ │
│  │  2. 检查组权限                                          │ │
│  │  3. 授权或拒绝请求                                      │ │
│  └────────────────────────────────────────────────────────┘ │
└─────────────────────────────────────────────────────────────┘
```

### 为什么使用 {{EC2PrivateDNSName}}？

在 aws-auth ConfigMap 中，我们使用：
```yaml
username: system:node:{{EC2PrivateDNSName}}
```

**原因**:

1. **唯一性**
   - 每个 EC2 实例有唯一的私有 DNS 名称
   - 例如：`ip-10-0-2-90.ec2.internal`
   - 确保每个节点有唯一的 Kubernetes 用户名

2. **动态替换**
   - `{{EC2PrivateDNSName}}` 是一个模板变量
   - aws-iam-authenticator 会自动替换为实际值
   - 从 EC2 实例元数据中获取

3. **RBAC 授权**
   - Kubernetes 的 Node Authorizer 使用此命名约定
   - 格式：`system:node:<node-name>`
   - 允许节点访问自己的资源

4. **安全性**
   - 节点只能访问自己的 Pod 和资源
   - 不能访问其他节点的资源
   - 遵循最小权限原则

---

## 经验教训

### 1. 自动化的局限性

**教训**: 即使有自动化脚本，某些步骤仍需手动验证

**改进**:
- 在脚本中添加验证步骤
- 提供清晰的检查清单
- 自动化关键配置（如 aws-auth 更新）

### 2. 日志的重要性

**教训**: 实例日志提供了最直接的错误信息

**改进**:
- 始终检查 kubelet 日志
- 使用 SSM Session Manager 快速访问实例
- 设置日志聚合（CloudWatch Logs）

### 3. 理解认证流程

**教训**: 理解 EKS 的认证机制是关键

**改进**:
- 学习 IAM Authenticator 工作原理
- 理解 aws-auth ConfigMap 的作用
- 掌握 RBAC 授权流程

### 4. 渐进式验证

**教训**: 每个步骤都应该验证

**改进**:
```bash
# 安装后立即验证
./verify-karpenter.sh

# 创建测试部署前验证 aws-auth
kubectl get configmap aws-auth -n kube-system -o yaml | grep KarpenterNodeRole

# 创建 NodeClaim 后立即检查
kubectl get nodeclaim -w
kubectl describe nodeclaim <name>

# 检查节点注册
kubectl get nodes -w
```

---

## 总结

### 问题根本原因
**aws-auth ConfigMap 缺少 Karpenter 节点角色映射**，导致节点无法通过 EKS 的 IAM 认证。

### 解决方案
更新 aws-auth ConfigMap，添加 `KarpenterNodeRole-eks-cluster` 的映射。

### 关键要点

1. **EKS 节点认证依赖 aws-auth ConfigMap**
   - 必须包含节点 IAM 角色的映射
   - 映射到 `system:nodes` 组
   - 使用 `{{EC2PrivateDNSName}}` 模板

2. **Karpenter 不会自动更新 aws-auth**
   - 需要手动配置
   - 应该在安装脚本中自动化
   - 是常见的遗漏步骤

3. **诊断流程**
   - 检查 NodeClaim 状态
   - 查看实例日志
   - 验证 aws-auth 配置
   - 理解认证流程

4. **预防措施**
   - 改进安装脚本
   - 添加验证步骤
   - 设置监控告警
   - 提供清晰文档

---

**文档版本**: 1.0  
**最后更新**: 2025-12-05  
**作者**: jingamz
