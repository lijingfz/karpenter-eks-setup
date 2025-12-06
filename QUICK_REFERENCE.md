# Karpenter 快速参考

## 常用命令

### 查看状态
```bash
# 查看 Karpenter Pod
kubectl get pods -n kube-system -l app.kubernetes.io/name=karpenter

# 查看 NodePool
kubectl get nodepool

# 查看 NodeClaim（Karpenter 创建的节点）
kubectl get nodeclaim

# 查看所有节点
kubectl get nodes
```

### 查看日志
```bash
# 实时查看日志
kubectl logs -f -n kube-system -l app.kubernetes.io/name=karpenter

# 查看最近 50 行日志
kubectl logs -n kube-system -l app.kubernetes.io/name=karpenter --tail=50
```

### 扩展测试
```bash
# 扩展测试部署
kubectl scale deployment inflate --replicas=5

# 观察节点创建
kubectl get nodes -w

# 缩减部署
kubectl scale deployment inflate --replicas=0

# 观察节点删除（约 1 分钟后）
kubectl get nodes -w
```

### 手动删除节点
```bash
# Karpenter 会优雅地驱逐 Pod 并终止实例
kubectl delete node <node-name>
```

### 更新配置
```bash
# 修改 NodePool
kubectl edit nodepool default

# 修改 EC2NodeClass
kubectl edit ec2nodeclass default

# 应用新配置
kubectl apply -f karpenter-nodepool.yaml
```

## 配置示例

### 仅使用按需实例
```yaml
requirements:
  - key: karpenter.sh/capacity-type
    operator: In
    values: ["on-demand"]
```

### 指定实例类型
```yaml
requirements:
  - key: node.kubernetes.io/instance-type
    operator: In
    values: ["c5.xlarge", "c5.2xlarge", "m5.xlarge"]
```

### 禁用节点整合
```yaml
disruption:
  consolidationPolicy: WhenEmpty  # 仅在完全空闲时删除
  consolidateAfter: Never         # 永不整合
```

### Pod 指定节点类型
```yaml
spec:
  nodeSelector:
    karpenter.sh/capacity-type: on-demand
  tolerations:
    - key: karpenter.sh/capacity-type
      operator: Equal
      value: spot
      effect: NoSchedule
```

## 故障排查

### Pod 无法调度
```bash
# 查看 Pod 事件
kubectl describe pod <pod-name>

# 查看 NodePool 状态
kubectl describe nodepool default

# 查看 Karpenter 日志
kubectl logs -n kube-system -l app.kubernetes.io/name=karpenter --tail=100
```

### 节点未加入集群
```bash
# 检查 NodeClaim
kubectl get nodeclaim
kubectl describe nodeclaim <nodeclaim-name>

# 检查 aws-auth ConfigMap
kubectl get configmap aws-auth -n kube-system -o yaml

# 检查 EC2 实例
aws ec2 describe-instances --filters "Name=tag:karpenter.sh/nodepool,Values=default"
```

### Karpenter Pod 崩溃
```bash
# 查看 Pod 日志
kubectl logs -n kube-system -l app.kubernetes.io/name=karpenter --previous

# 检查 IAM 角色
aws iam get-role --role-name eks-cluster-karpenter

# 重启 Karpenter
kubectl rollout restart deployment karpenter -n kube-system
```

## 监控指标

### Karpenter 指标端点
```bash
# 端口转发到 Karpenter 指标端点
kubectl port-forward -n kube-system svc/karpenter 8080:8080

# 访问指标
curl http://localhost:8080/metrics
```

### 关键指标
- `karpenter_nodeclaims_created` - 创建的节点数
- `karpenter_nodeclaims_terminated` - 终止的节点数
- `karpenter_pods_state` - Pod 状态分布
- `karpenter_nodepool_usage` - NodePool 资源使用率

## 成本优化技巧

1. **优先使用 Spot 实例** - 节省高达 90% 成本
2. **启用节点整合** - 自动删除未充分利用的节点
3. **设置合理的资源请求** - 避免过度配置
4. **使用多种实例类型** - 提高 Spot 可用性
5. **定期审查实例分布** - 优化成本效益

## 安全最佳实践

1. **使用 IMDSv2** - 已在 EC2NodeClass 中启用
2. **启用 EBS 加密** - 已在配置中启用
3. **最小权限原则** - 定期审查 IAM 策略
4. **网络隔离** - 使用安全组和网络策略
5. **定期更新** - 保持 Karpenter 和 AMI 最新

## 有用的链接

- [Karpenter 文档](https://karpenter.sh/)
- [故障排查指南](https://karpenter.sh/docs/troubleshooting/)
- [最佳实践](https://aws.github.io/aws-eks-best-practices/karpenter/)
- [GitHub Issues](https://github.com/aws/karpenter-provider-aws/issues)

---

**提示**: 将此文件保存为书签，方便日常使用！
