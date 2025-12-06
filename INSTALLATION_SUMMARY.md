# Karpenter 安装总结

## 安装状态

✅ **安装成功** - Karpenter v1.8.0 已成功安装到 EKS 集群

## 安装信息

- **集群名称**: eks-cluster
- **AWS 区域**: us-east-1
- **AWS 账户**: 890717383483
- **Karpenter 版本**: 1.8.0
- **Kubernetes 版本**: 1.34
- **安装命名空间**: kube-system
- **安装时间**: 2025-12-05

## 已创建的资源

### AWS IAM 资源

1. **Karpenter 控制器 IAM 角色**
   - 角色名称: `eks-cluster-karpenter`
   - ARN: `arn:aws:iam::890717383483:role/eks-cluster-karpenter`
   - 用途: Karpenter 控制器使用 IRSA 访问 AWS API

2. **Karpenter 控制器策略**
   - 策略名称: `KarpenterControllerPolicy-eks-cluster`
   - ARN: `arn:aws:iam::890717383483:policy/KarpenterControllerPolicy-eks-cluster`
   - 权限: EC2、IAM、EKS 相关操作权限

3. **Karpenter 节点 IAM 角色**
   - 角色名称: `KarpenterNodeRole-eks-cluster`
   - ARN: `arn:aws:iam::890717383483:role/KarpenterNodeRole-eks-cluster`
   - 用途: Karpenter 创建的 EC2 实例使用此角色
   - 附加策略:
     - AmazonEKSWorkerNodePolicy
     - AmazonEKS_CNI_Policy
     - AmazonEC2ContainerRegistryReadOnly
     - AmazonSSMManagedInstanceCore

### Kubernetes 资源

1. **Karpenter Deployment**
   - 命名空间: kube-system
   - 副本数: 2/2 (运行中)
   - 容器镜像: public.ecr.aws/karpenter/karpenter:1.8.0

2. **NodePool**
   - 名称: default
   - 状态: Ready
   - 资源限制: 1000 CPU, 1000Gi 内存
   - 整合策略: WhenEmptyOrUnderutilized

3. **EC2NodeClass**
   - 名称: default
   - 状态: Ready
   - AMI 系列: Amazon Linux 2023
   - 实例类型: c、m、r 系列（第 3 代及以上）
   - 容量类型: Spot 和按需实例混合

### AWS 资源标签

已为以下资源添加 `karpenter.sh/discovery=eks-cluster` 标签：

- **子网**: 
  - subnet-06bd15a3a55a71c41
  - subnet-0f52a05147e1b05d0

- **安全组**:
  - sg-0b271589c079c5853

## 配置文件

项目包含以下配置文件：

1. **install-karpenter.sh** - 自动化安装脚本
2. **karpenter-nodepool.yaml** - NodePool 和 EC2NodeClass 配置
3. **test-deployment.yaml** - 测试部署配置
4. **verify-karpenter.sh** - 验证脚本
5. **README.md** - 完整的使用文档

## 已知问题和解决方案

### 问题 1: Feature Gates 配置错误

**症状**: 初始安装时 Karpenter Pod 崩溃，错误信息为 "parsing feature gates, invalid value of StaticCapacity"

**解决方案**: 已通过 Helm upgrade 添加 `settings.featureGates.staticCapacity=false` 参数解决

### 问题 2: EC2NodeClass 缺少 amiSelectorTerms

**症状**: 应用 EC2NodeClass 时报错 "spec.amiSelectorTerms: Required value"

**解决方案**: 已在配置中添加 `amiSelectorTerms` 使用 `alias: al2023@latest`

### 问题 3: SQS 队列不存在

**症状**: Karpenter 日志显示 "The specified queue does not exist"

**影响**: 不影响基本功能，但 Spot 实例中断处理功能不可用

**解决方案**: 如需启用 Spot 中断处理，需要创建 SQS 队列和 EventBridge 规则。可以参考以下命令：

```bash
# 创建 SQS 队列
aws sqs create-queue --queue-name eks-cluster --region us-east-1

# 配置 EventBridge 规则（需要额外配置）
```

### 问题 4: IAM ListInstanceProfiles 权限不足

**症状**: 日志显示 "User is not authorized to perform: iam:ListInstanceProfiles"

**影响**: 实例配置文件垃圾回收功能不可用，但不影响节点创建

**解决方案**: 如需启用此功能，可以在 Karpenter 控制器策略中添加以下权限：

```json
{
  "Sid": "AllowListInstanceProfiles",
  "Effect": "Allow",
  "Action": "iam:ListInstanceProfiles",
  "Resource": "*"
}
```

## 测试结果

### 自动扩展测试

已创建测试部署并扩展到 3 个副本：

```bash
kubectl scale deployment inflate --replicas=3
```

**结果**: 
- ✅ Karpenter 检测到待调度的 Pod
- ✅ 创建了 NodeClaim: default-4jsnm
- ✅ 启动了 EC2 实例: i-03fdfa47bf1bb46dc (c5a.xlarge, Spot)
- ⏳ 节点正在加入集群（需要 2-3 分钟）

## 下一步操作

### 1. 等待节点就绪

```bash
# 监控节点状态
kubectl get nodes -w

# 监控 Pod 状态
kubectl get pods -l app=inflate -w
```

### 2. 验证自动扩展

```bash
# 查看 Pod 是否已调度到新节点
kubectl get pods -l app=inflate -o wide

# 查看节点详情
kubectl describe node <node-name>
```

### 3. 测试节点缩减

```bash
# 缩减部署
kubectl scale deployment inflate --replicas=0

# 观察节点删除（约 1 分钟后）
kubectl get nodes -w
```

### 4. 运行验证脚本

```bash
./verify-karpenter.sh
```

### 5. 自定义配置

根据实际需求修改 `karpenter-nodepool.yaml`：

- 调整实例类型范围
- 修改资源限制
- 配置整合策略
- 调整根卷大小

## 监控和维护

### 查看 Karpenter 日志

```bash
# 实时查看日志
kubectl logs -f -n kube-system -l app.kubernetes.io/name=karpenter

# 查看最近的日志
kubectl logs -n kube-system -l app.kubernetes.io/name=karpenter --tail=100
```

### 查看 Karpenter 指标

```bash
# 查看 NodePool 状态
kubectl describe nodepool default

# 查看 NodeClaim 状态
kubectl get nodeclaim

# 查看节点标签
kubectl get nodes --show-labels
```

### 更新 Karpenter

```bash
# 更新到新版本
export NEW_VERSION="1.8.1"
helm upgrade karpenter oci://public.ecr.aws/karpenter/karpenter \
  --version "${NEW_VERSION}" \
  --namespace kube-system \
  --reuse-values
```

## 成本优化建议

1. **优先使用 Spot 实例** - 当前配置已启用 Spot 实例，可节省高达 90% 的成本
2. **启用节点整合** - 当前配置已启用，会自动删除未充分利用的节点
3. **设置合理的资源限制** - 避免过度扩展
4. **监控实例类型分布** - 确保使用成本效益高的实例类型
5. **定期审查 NodePool 配置** - 根据实际工作负载调整

## 安全建议

1. ✅ 已启用 EBS 卷加密
2. ✅ 已强制使用 IMDSv2
3. ✅ 使用 IRSA 进行身份验证
4. ⚠️ 建议定期更新 Karpenter 版本
5. ⚠️ 建议启用 VPC Flow Logs 监控网络流量
6. ⚠️ 建议配置 Pod Security Standards

## 故障排查

如遇到问题，请按以下顺序检查：

1. 运行验证脚本: `./verify-karpenter.sh`
2. 查看 Karpenter 日志
3. 检查 NodePool 和 EC2NodeClass 状态
4. 验证 IAM 角色和策略配置
5. 检查子网和安全组标签
6. 参考 README.md 中的故障排查章节

## 相关文档

- [Karpenter 官方文档](https://karpenter.sh/)
- [AWS EKS 最佳实践](https://aws.github.io/aws-eks-best-practices/)
- [项目 README](./README.md)

## 支持

如有问题或需要帮助，请：

1. 查看项目 README.md
2. 运行 verify-karpenter.sh 收集诊断信息
3. 查看 Karpenter 官方文档
4. 提交 GitHub Issue

---

**安装完成时间**: 2025-12-05 12:10 UTC
**安装人员**: jingamz
**文档版本**: 1.0
