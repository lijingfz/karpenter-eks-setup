# Karpenter 安装指南

## 项目简介

本项目提供了在现有 Amazon EKS 集群上安装和配置 Karpenter 的完整脚本和配置文件。Karpenter 是一个开源的 Kubernetes 节点自动扩展工具，能够根据 Pod 的资源需求自动创建和删除节点，优化集群成本和性能。

## 功能特性

- 🚀 自动化安装流程 - 一键安装 Karpenter 到现有 EKS 集群
- 🔐 完整的 IAM 权限配置 - 自动创建和配置所需的 IAM 角色和策略
- 📊 智能节点管理 - 支持 Spot 和按需实例的混合使用
- 💰 成本优化 - 自动整合和删除未充分利用的节点
- 🔧 灵活配置 - 提供可定制的 NodePool 和 EC2NodeClass 配置

## 前置要求

在开始安装之前，请确保已安装以下工具：

1. **AWS CLI** - AWS 命令行工具
   ```bash
   aws --version
   ```

2. **kubectl** - Kubernetes 命令行工具
   ```bash
   kubectl version --client
   ```

3. **helm** - Kubernetes 包管理器
   ```bash
   helm version
   ```

4. **eksctl** (可选) - EKS 集群管理工具
   ```bash
   eksctl version
   ```

5. **AWS 凭证配置** - 确保 AWS CLI 已正确配置
   ```bash
   aws sts get-caller-identity
   ```

## 安装说明

### 步骤 1: 准备安装脚本

确保安装脚本具有执行权限：

```bash
chmod +x install-karpenter.sh
```

### 步骤 2: 检查并修改配置

打开 `install-karpenter.sh` 文件，根据你的环境修改以下变量：

```bash
export CLUSTER_NAME="eks-cluster"        # 你的 EKS 集群名称
export AWS_REGION="us-east-1"            # AWS 区域
export KARPENTER_VERSION="1.8.0"         # Karpenter 版本
export K8S_VERSION="1.34"                # Kubernetes 版本
```

### 步骤 3: 执行安装脚本

运行安装脚本：

```bash
./install-karpenter.sh
```

脚本将自动完成以下操作：
1. 创建 Karpenter 控制器 IAM 角色
2. 创建 Karpenter 节点 IAM 角色
3. 配置必要的 IAM 策略
4. 标记子网和安全组
5. 使用 Helm 安装 Karpenter

### 步骤 4: 创建 NodePool 和 EC2NodeClass

安装完成后，应用 NodePool 配置：

```bash
kubectl apply -f karpenter-nodepool.yaml
```

验证资源创建成功：

```bash
# 查看 NodePool
kubectl get nodepool

# 查看 EC2NodeClass
kubectl get ec2nodeclass
```

### 步骤 5: 测试自动扩展

部署测试应用：

```bash
# 应用测试部署
kubectl apply -f test-deployment.yaml

# 扩展到 5 个副本，触发 Karpenter 创建新节点
kubectl scale deployment inflate --replicas=5

# 观察节点创建过程
kubectl get nodes -w

# 查看 Karpenter 日志
kubectl logs -f -n kube-system -l app.kubernetes.io/name=karpenter
```

### 步骤 6: 测试节点缩减

删除测试部署，观察节点自动删除：

```bash
# 缩减副本数
kubectl scale deployment inflate --replicas=0

# 或直接删除部署
kubectl delete deployment inflate

# 观察节点删除过程（约 1 分钟后开始）
kubectl get nodes -w
```

## 配置说明

### NodePool 配置

`karpenter-nodepool.yaml` 文件定义了节点池的规格：

- **实例类型**: 支持 c、m、r 系列（计算优化、通用、内存优化）
- **实例代数**: 第 3 代及以上
- **容量类型**: Spot 和按需实例混合
- **资源限制**: 最多 1000 CPU 核心和 1000 GiB 内存
- **整合策略**: 自动删除空闲或利用率不足的节点

### EC2NodeClass 配置

`karpenter-nodepool.yaml` 文件中的 EC2NodeClass 定义了 AWS EC2 实例的具体配置：

- **AMI 系列**: Amazon Linux 2023
- **根卷配置**: 100 GiB gp3 卷，启用加密
- **安全配置**: 强制使用 IMDSv2
- **标签**: 自动为实例添加管理标签

### 自定义配置

你可以根据需要修改以下配置：

1. **实例类型限制**
   ```yaml
   - key: karpenter.k8s.aws/instance-category
     operator: In
     values: ["c", "m", "r", "t"]  # 添加 t 系列（突发性能实例）
   ```

2. **仅使用按需实例**
   ```yaml
   - key: karpenter.sh/capacity-type
     operator: In
     values: ["on-demand"]  # 移除 "spot"
   ```

3. **调整资源限制**
   ```yaml
   limits:
     cpu: 500      # 减少到 500 核心
     memory: 500Gi # 减少到 500 GiB
   ```

4. **修改整合策略**
   ```yaml
   disruption:
     consolidationPolicy: WhenEmpty  # 仅在节点完全空闲时删除
     consolidateAfter: 5m            # 增加等待时间到 5 分钟
   ```

## 使用方法

### 查看 Karpenter 状态

```bash
# 查看 Karpenter Pod 状态
kubectl get pods -n kube-system -l app.kubernetes.io/name=karpenter

# 查看 Karpenter 日志
kubectl logs -n kube-system -l app.kubernetes.io/name=karpenter -f

# 查看 NodePool 状态
kubectl describe nodepool default

# 查看 EC2NodeClass 状态
kubectl describe ec2nodeclass default
```

### 手动删除 Karpenter 管理的节点

```bash
# 列出所有节点
kubectl get nodes

# 删除特定节点（Karpenter 会优雅地驱逐 Pod）
kubectl delete node <node-name>
```

### 暂停自动扩展

如果需要暂时禁用 Karpenter：

```bash
# 缩减 Karpenter 部署到 0 副本
kubectl scale deployment karpenter -n kube-system --replicas=0

# 恢复 Karpenter
kubectl scale deployment karpenter -n kube-system --replicas=2
```

## 故障排查

### 问题 1: Karpenter Pod 无法启动

**症状**: Karpenter Pod 处于 CrashLoopBackOff 状态

**解决方案**:
```bash
# 查看详细日志
kubectl logs -n kube-system -l app.kubernetes.io/name=karpenter --tail=100

# 检查 IAM 角色配置
kubectl describe serviceaccount karpenter -n kube-system

# 验证 IRSA 配置
aws iam get-role --role-name eks-cluster-karpenter
```

### 问题 2: 节点无法创建

**症状**: Pod 保持 Pending 状态，但没有新节点创建

**解决方案**:
```bash
# 检查 NodePool 事件
kubectl describe nodepool default

# 检查子网和安全组标签
aws ec2 describe-subnets --filters "Name=tag:karpenter.sh/discovery,Values=eks-cluster"
aws ec2 describe-security-groups --filters "Name=tag:karpenter.sh/discovery,Values=eks-cluster"

# 验证 IAM 权限
aws iam simulate-principal-policy \
  --policy-source-arn arn:aws:iam::$(aws sts get-caller-identity --query Account --output text):role/eks-cluster-karpenter \
  --action-names ec2:RunInstances ec2:CreateFleet
```

### 问题 3: 节点创建后 Pod 仍然 Pending

**症状**: 新节点已创建，但 Pod 无法调度

**解决方案**:
```bash
# 检查节点状态
kubectl get nodes
kubectl describe node <node-name>

# 检查 aws-auth ConfigMap
kubectl get configmap aws-auth -n kube-system -o yaml

# 验证节点 IAM 角色
aws iam get-role --role-name KarpenterNodeRole-eks-cluster
```

### 问题 4: Spot 实例频繁中断

**症状**: Spot 实例经常被回收

**解决方案**:
修改 NodePool 配置，增加按需实例的权重或仅使用按需实例：

```yaml
- key: karpenter.sh/capacity-type
  operator: In
  values: ["on-demand"]  # 仅使用按需实例
```

## 卸载说明

如果需要卸载 Karpenter：

```bash
# 1. 删除所有 Karpenter 管理的节点
kubectl delete nodepool --all

# 2. 等待节点删除完成
kubectl get nodes -w

# 3. 卸载 Helm Chart
helm uninstall karpenter -n kube-system

# 4. 删除 IAM 角色和策略
aws iam detach-role-policy \
  --role-name eks-cluster-karpenter \
  --policy-arn arn:aws:iam::$(aws sts get-caller-identity --query Account --output text):policy/KarpenterControllerPolicy-eks-cluster

aws iam delete-role --role-name eks-cluster-karpenter

aws iam delete-policy \
  --policy-arn arn:aws:iam::$(aws sts get-caller-identity --query Account --output text):policy/KarpenterControllerPolicy-eks-cluster

# 5. 删除节点 IAM 角色
aws iam detach-role-policy --role-name KarpenterNodeRole-eks-cluster --policy-arn arn:aws:iam::aws:policy/AmazonEKSWorkerNodePolicy
aws iam detach-role-policy --role-name KarpenterNodeRole-eks-cluster --policy-arn arn:aws:iam::aws:policy/AmazonEKS_CNI_Policy
aws iam detach-role-policy --role-name KarpenterNodeRole-eks-cluster --policy-arn arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly
aws iam detach-role-policy --role-name KarpenterNodeRole-eks-cluster --policy-arn arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore

aws iam delete-role --role-name KarpenterNodeRole-eks-cluster

# 6. 移除资源标签
# 需要手动移除子网和安全组上的 karpenter.sh/discovery 标签
```

## 最佳实践

1. **成本优化**
   - 优先使用 Spot 实例以降低成本
   - 设置合理的资源限制避免过度扩展
   - 启用节点整合以删除未充分利用的节点

2. **可靠性**
   - 混合使用 Spot 和按需实例
   - 为关键工作负载使用按需实例
   - 配置 Pod Disruption Budgets (PDB)

3. **安全性**
   - 启用 EBS 卷加密
   - 使用 IMDSv2
   - 定期更新 Karpenter 版本
   - 遵循最小权限原则配置 IAM 角色

4. **监控**
   - 监控 Karpenter 日志
   - 设置 CloudWatch 告警
   - 跟踪节点创建和删除事件
   - 监控 Spot 实例中断率

## 相关资源

- [Karpenter 官方文档](https://karpenter.sh/)
- [Karpenter GitHub 仓库](https://github.com/aws/karpenter-provider-aws)
- [AWS EKS 最佳实践](https://aws.github.io/aws-eks-best-practices/)
- [Kubernetes 节点自动扩展](https://kubernetes.io/docs/concepts/cluster-administration/cluster-autoscaling/)

## 许可证

本项目采用 MIT 许可证。详见 LICENSE 文件。

## 贡献

欢迎提交 Issue 和 Pull Request！

## 联系方式

如有问题或建议，请通过以下方式联系：

- 提交 GitHub Issue
- 发送邮件至项目维护者

---

**注意**: 本安装脚本会在你的 AWS 账户中创建资源，可能会产生费用。请在使用前仔细阅读文档并了解相关成本。
