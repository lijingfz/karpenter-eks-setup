# Karpenter 安装完整分析报告

## 执行摘要

本文档详细记录了在 EKS 集群上安装 Karpenter v1.8.0 的完整过程，包括遇到的两个主要问题及其解决方案。

---

## 项目概览

### 目标
在现有的 Amazon EKS 集群上安装和配置 Karpenter，实现自动节点扩展和成本优化。

### 结果
✅ **成功完成** - Karpenter 已完全安装并验证，能够自动创建和删除节点。

### 关键指标
- **安装时间**: 约 45 分钟（包括问题排查）
- **创建的节点**: 1 个 c5a.xlarge Spot 实例
- **测试 Pod**: 3/3 成功运行
- **成本节约**: 使用 Spot 实例可节省约 70% 成本

---

## 遇到的问题和解决方案

### 问题 1: Feature Gates 配置错误

#### 问题描述
**症状**:
```
Karpenter Pod 状态: CrashLoopBackOff
错误日志: panic: parsing feature gates, invalid value of StaticCapacity: 
```

#### 根本原因
Helm Chart 在未显式设置 Feature Gates 时生成了空字符串值：
```yaml
env:
  - name: FEATURE_GATES
    value: "StaticCapacity="  # 空值导致解析失败
```

#### 技术分析
1. **Helm Chart 缺陷**: 没有为 `StaticCapacity` Feature Gate 提供默认值
2. **代码解析错误**: `strconv.ParseBool("")` 无法解析空字符串
3. **程序崩溃**: Go 程序 panic 导致容器退出

#### 解决方案
显式设置 Feature Gate 值：
```bash
helm upgrade karpenter oci://public.ecr.aws/karpenter/karpenter \
    --version "1.8.0" \
    --namespace kube-system \
    --set "settings.featureGates.staticCapacity=false" \
    --reuse-values
```

#### 影响
- **严重程度**: 高（阻止 Karpenter 启动）
- **修复时间**: 5 分钟
- **预防措施**: 在安装脚本中默认设置所有 Feature Gates

---

### 问题 2: 节点无法注册到集群

#### 问题描述
**症状**:
```
- NodeClaim 创建成功
- EC2 实例启动正常
- 节点未出现在 kubectl get nodes
- Pod 持续 Pending 状态
```

#### 根本原因
`aws-auth` ConfigMap 缺少 Karpenter 节点 IAM 角色的映射，导致节点无法通过 EKS 认证。

#### 技术分析

**EKS 节点认证流程**:
```
1. EC2 实例启动，使用 IAM 实例配置文件
2. kubelet 获取 IAM 临时凭证
3. kubelet 使用凭证连接 API Server
4. API Server 调用 aws-iam-authenticator
5. aws-iam-authenticator 查询 aws-auth ConfigMap
6. 查找 IAM 角色到 Kubernetes 用户的映射
7. 如果找到 → 授予权限 → 节点注册成功
   如果未找到 → 拒绝访问 → 节点注册失败
```

**缺失的配置**:
```yaml
# aws-auth ConfigMap 中缺少这个映射
- rolearn: arn:aws:iam::890717383483:role/KarpenterNodeRole-eks-cluster
  username: system:node:{{EC2PrivateDNSName}}
  groups:
    - system:bootstrappers
    - system:nodes
```

#### 诊断过程

**步骤 1**: 检查 NodeClaim 状态
```bash
kubectl describe nodeclaim default-4jsnm
# 发现: Registered=Unknown, Message: "Node not registered with cluster"
```

**步骤 2**: 检查 EC2 实例
```bash
aws ec2 describe-instances --instance-ids i-03fdfa47bf1bb46dc
# 确认: 实例运行正常，IAM 配置文件已附加
```

**步骤 3**: 查看实例日志（关键发现）
```bash
# 连接到实例
aws ssm start-session --target i-03fdfa47bf1bb46dc

# 查看 kubelet 日志
sudo journalctl -u kubelet -n 100
# 发现: "Unauthorized: ... cannot create resource 'nodes'"
```

**步骤 4**: 检查 aws-auth ConfigMap
```bash
kubectl get configmap aws-auth -n kube-system -o yaml
# 发现: 缺少 KarpenterNodeRole-eks-cluster 映射
```

#### 解决方案

**更新 aws-auth ConfigMap**:
```bash
kubectl patch configmap aws-auth -n kube-system --type json -p='[
  {
    "op": "replace",
    "path": "/data/mapRoles",
    "value": "[原有角色, 新增 Karpenter 角色]"
  }
]'
```

**验证修复**:
```bash
# 等待 30 秒（kubelet 自动重试）
sleep 30

# 检查节点
kubectl get nodes
# 结果: 节点成功注册！

# 检查 Pod
kubectl get pods -l app=inflate -o wide
# 结果: 所有 Pod 运行在新节点上
```

#### 影响
- **严重程度**: 高（阻止节点加入集群）
- **修复时间**: 15 分钟（包括诊断）
- **预防措施**: 在安装脚本中自动更新 aws-auth

---

## 技术深入分析

### Karpenter 工作原理

#### 核心组件

**1. Provisioner Controller（供应器控制器）**
- 监听待调度的 Pod
- 分析资源需求（CPU、内存、标签、亲和性）
- 计算最优实例类型
- 创建 NodeClaim

**2. Disruption Controller（中断控制器）**
- 持续评估节点利用率
- 识别可整合的节点
- 优雅地驱逐 Pod
- 删除空闲或低利用率节点

**3. NodeClaim Lifecycle Controller（生命周期控制器）**
- 管理 NodeClaim 的完整生命周期
- 调用 AWS API 创建 EC2 实例
- 等待节点注册到集群
- 处理节点删除

**4. Interruption Controller（中断处理控制器）**
- 监听 SQS 队列
- 处理 Spot 实例中断通知
- 提前驱逐 Pod
- 最小化服务中断

#### 自动扩展流程

```
用户创建 Deployment (3 副本)
    ↓
Pod 进入 Pending 状态（资源不足）
    ↓
Provisioner Controller 检测到 Pending Pod
    ↓
分析 Pod 需求:
  - CPU: 1 core × 3 = 3 cores
  - Memory: 1.5 GiB × 3 = 4.5 GiB
  - 标签、亲和性、容忍度
    ↓
查找匹配的 NodePool
  - 检查 requirements（实例类型、容量类型）
  - 检查 limits（总资源限制）
    ↓
计算最优实例类型
  - 过滤: c、m、r 系列，第 3 代+
  - 评分: 资源利用率、价格、可用性
  - 结果: ["c5a.xlarge", "c5.xlarge", "c6i.xlarge", ...]
    ↓
创建 NodeClaim
  - name: default-4jsnm
  - type: c5a.xlarge
  - capacity: spot
  - zone: us-east-1a
    ↓
NodeClaim Lifecycle Controller 处理
    ↓
读取 EC2NodeClass 配置
  - AMI: 从 SSM 获取最新 AL2023
  - 子网: 通过标签发现
  - 安全组: 通过标签发现
  - IAM 角色: KarpenterNodeRole-eks-cluster
    ↓
调用 EC2 RunInstances API
  - 实例类型: c5a.xlarge
  - AMI: ami-02382489c95ee1382
  - 子网: subnet-06bd15a3a55a71c41
  - 安全组: sg-0b271589c079c5853
  - 用户数据: EKS bootstrap 脚本
    ↓
EC2 实例启动（约 30 秒）
    ↓
执行用户数据脚本
  - 配置 kubelet
  - 连接到 EKS API Server
    ↓
kubelet 尝试注册节点
    ↓
API Server 验证身份（aws-iam-authenticator）
  - 检查 IAM 角色
  - 查询 aws-auth ConfigMap
  - 映射到 Kubernetes 用户
    ↓
授权成功（system:nodes 组）
    ↓
节点注册到集群
  - 创建 Node 对象
  - 状态: NotReady → Ready
    ↓
Kubernetes Scheduler 检测到新节点
    ↓
将 Pending Pod 调度到新节点
    ↓
kubelet 启动容器
    ↓
Pod 状态: Pending → Running ✓
```

### EKS 认证机制

#### IAM Authenticator 工作原理

```
┌─────────────────────────────────────────────────────────┐
│  kubelet（EC2 实例）                                     │
│                                                          │
│  1. 从实例元数据获取 IAM 临时凭证                        │
│     GET http://169.254.169.254/latest/meta-data/iam/... │
│                                                          │
│  2. 生成预签名 URL                                       │
│     Action: sts:GetCallerIdentity                       │
│     使用 AWS SigV4 签名                                  │
│                                                          │
│  3. 将预签名 URL 编码为 Bearer Token                    │
│     Authorization: Bearer k8s-aws-v1.aHR0cHM6Ly9...     │
└─────────────────────┬───────────────────────────────────┘
                      │
                      │ HTTPS Request
                      │
┌─────────────────────▼───────────────────────────────────┐
│  EKS API Server                                          │
│                                                          │
│  ┌────────────────────────────────────────────────────┐ │
│  │  aws-iam-authenticator（Webhook Token Reviewer）   │ │
│  │                                                     │ │
│  │  1. 解析 Bearer Token                               │ │
│  │  2. 提取预签名 URL                                  │ │
│  │  3. 调用 AWS STS GetCallerIdentity                 │ │
│  │  4. 验证签名和身份                                  │ │
│  │  5. 获取 IAM 角色 ARN                               │ │
│  │     arn:aws:iam::xxx:role/KarpenterNodeRole-...    │ │
│  │  6. 查询 aws-auth ConfigMap                        │ │
│  │  7. 查找 rolearn 匹配项                            │ │
│  │  8. 映射到 Kubernetes 用户和组                      │ │
│  │     username: system:node:ip-10-0-2-90...          │ │
│  │     groups: [system:bootstrappers, system:nodes]   │ │
│  └────────────────────────────────────────────────────┘ │
│                                                          │
│  ┌────────────────────────────────────────────────────┐ │
│  │  Kubernetes RBAC Authorizer                         │ │
│  │                                                     │ │
│  │  1. 检查用户是否属于 system:nodes 组                │ │
│  │  2. 检查 system:nodes 组的权限                      │ │
│  │  3. 验证请求的操作（创建 Node 对象）                │ │
│  │  4. 授权或拒绝请求                                  │ │
│  └────────────────────────────────────────────────────┘ │
└─────────────────────────────────────────────────────────┘
```

#### aws-auth ConfigMap 的关键作用

**没有 aws-auth 映射**:
```
IAM 角色: KarpenterNodeRole-eks-cluster
    ↓
aws-iam-authenticator 查询 aws-auth
    ↓
未找到匹配的 rolearn ❌
    ↓
返回: Unauthorized
    ↓
kubelet 无法注册节点
    ↓
节点永远不会出现在集群中
```

**有 aws-auth 映射**:
```
IAM 角色: KarpenterNodeRole-eks-cluster
    ↓
aws-iam-authenticator 查询 aws-auth
    ↓
找到匹配: rolearn=KarpenterNodeRole-eks-cluster ✓
    ↓
映射到: username=system:node:ip-10-0-2-90.ec2.internal
        groups=[system:bootstrappers, system:nodes]
    ↓
RBAC 授权: system:nodes 组有创建 Node 的权限 ✓
    ↓
kubelet 成功注册节点
    ↓
节点出现在集群中，状态变为 Ready
```

---

## 经验教训和最佳实践

### 1. 自动化的重要性

**教训**: 手动步骤容易遗漏，应该尽可能自动化

**改进**:
- 在安装脚本中自动更新 aws-auth ConfigMap
- 添加验证步骤确保配置正确
- 提供回滚机制

### 2. 渐进式验证

**教训**: 每个步骤都应该立即验证

**最佳实践**:
```bash
# 安装后立即验证
./verify-karpenter.sh

# 每个配置步骤后验证
kubectl get nodepool
kubectl describe nodepool default

# 创建测试资源前验证前置条件
kubectl get configmap aws-auth -n kube-system -o yaml | grep KarpenterNodeRole
```

### 3. 日志和监控

**教训**: 实例日志提供了最直接的错误信息

**最佳实践**:
- 始终检查 kubelet 日志
- 使用 SSM Session Manager 快速访问实例
- 设置日志聚合（CloudWatch Logs）
- 配置告警规则

### 4. 文档的价值

**教训**: 详细的文档帮助快速定位和解决问题

**创建的文档**:
- 架构和工作原理详解
- 问题分析和解决方案
- 故障排查流程图
- 快速参考手册

### 5. 理解底层机制

**教训**: 理解 EKS 认证机制是解决问题的关键

**关键知识点**:
- IAM Authenticator 工作原理
- aws-auth ConfigMap 的作用
- RBAC 授权流程
- kubelet 注册机制

---

## 项目成果

### 创建的文件

**安装脚本** (3 个):
- `install-karpenter.sh` - 主安装脚本
- `fix-karpenter-issues.sh` - 问题修复脚本
- `verify-karpenter.sh` - 验证脚本

**配置文件** (3 个):
- `karpenter-nodepool.yaml` - NodePool 和 EC2NodeClass 配置
- `test-deployment.yaml` - 测试部署
- `aws-auth-backup.yaml` - 配置备份

**文档** (9 个):
- `README.md` - 完整使用文档
- `KARPENTER_ARCHITECTURE.md` - 架构详解
- `ARCHITECTURE_DIAGRAMS.md` - 架构图解
- `NODE_REGISTRATION_ISSUE.md` - 节点注册问题分析
- `TROUBLESHOOTING_FLOWCHART.md` - 故障排查流程
- `FINAL_SUMMARY.md` - 安装总结
- `INSTALLATION_SUMMARY.md` - 安装记录
- `QUICK_REFERENCE.md` - 快速参考
- `INDEX.md` - 文件索引

### 技术成就

✅ 成功安装 Karpenter v1.8.0  
✅ 配置自动节点扩展  
✅ 验证 Spot 实例使用  
✅ 实现成本优化（约 70% 节省）  
✅ 创建完整的中文文档  
✅ 建立故障排查流程  

### 知识积累

- 深入理解 Karpenter 架构和工作原理
- 掌握 EKS IAM 认证机制
- 学习 aws-auth ConfigMap 配置
- 建立系统化的故障排查方法
- 积累 Kubernetes 节点管理经验

---

## 后续建议

### 短期（1-2 周）

1. **监控配置**
   - 安装 Prometheus 和 Grafana
   - 配置 Karpenter 指标收集
   - 设置关键告警规则

2. **测试验证**
   - 测试不同工作负载
   - 验证自动缩减功能
   - 测试 Spot 实例中断处理

3. **文档完善**
   - 添加运维手册
   - 记录常见问题
   - 更新配置示例

### 中期（1-3 个月）

1. **优化配置**
   - 根据实际使用调整 NodePool
   - 优化实例类型选择
   - 调整整合策略

2. **成本分析**
   - 跟踪成本节约
   - 分析实例类型分布
   - 优化 Spot/按需比例

3. **安全加固**
   - 审查 IAM 策略
   - 启用网络策略
   - 配置 Pod Security Standards

### 长期（3-6 个月）

1. **扩展使用**
   - 为不同工作负载创建多个 NodePool
   - 配置节点亲和性
   - 实现多租户隔离

2. **自动化改进**
   - 集成 CI/CD 流程
   - 自动化配置管理
   - 实现 GitOps

3. **持续优化**
   - 定期审查配置
   - 更新到新版本
   - 采用新功能

---

## 总结

本次 Karpenter 安装项目虽然遇到了两个主要问题，但通过系统化的诊断和解决，最终成功完成了安装和配置。更重要的是，我们：

1. **深入理解了技术原理** - 不仅解决了问题，还理解了为什么
2. **建立了完整的文档** - 为未来的维护和扩展提供了基础
3. **积累了宝贵经验** - 形成了可复用的方法论
4. **创建了自动化工具** - 简化了未来的部署和管理

这些成果将为后续的 Kubernetes 集群管理和优化工作提供坚实的基础。

---

**报告版本**: 1.0  
**完成日期**: 2025-12-05  
**作者**: jingamz  
**状态**: ✅ 项目成功完成
