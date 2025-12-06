# Karpenter 安装项目文件索引

## 📁 项目文件清单

### 🚀 安装脚本
| 文件名 | 大小 | 说明 |
|--------|------|------|
| `install-karpenter.sh` | 9.4K | 主安装脚本，自动化安装 Karpenter |
| `fix-karpenter-issues.sh` | 11K | 问题修复脚本，解决 SQS 和 IAM 权限问题 |
| `verify-karpenter.sh` | 2.3K | 验证脚本，检查安装状态 |

### ⚙️ 配置文件
| 文件名 | 大小 | 说明 |
|--------|------|------|
| `karpenter-nodepool.yaml` | 2.7K | NodePool 和 EC2NodeClass 配置 |
| `test-deployment.yaml` | 981B | 测试部署配置 |
| `aws-auth-backup.yaml` | 1.3K | aws-auth ConfigMap 备份 |

### 📚 文档文件
| 文件名 | 大小 | 说明 |
|--------|------|------|
| `README.md` | 9.5K | 完整的使用文档和故障排查指南 |
| `COMPLETE_ANALYSIS.md` | 新增 | 完整分析报告（推荐首先阅读）|
| `KARPENTER_ARCHITECTURE.md` | 新增 | Karpenter 架构和工作原理详解 |
| `ARCHITECTURE_DIAGRAMS.md` | 新增 | 架构图解和流程图 |
| `NODE_REGISTRATION_ISSUE.md` | 新增 | 节点注册问题深度分析 |
| `TROUBLESHOOTING_FLOWCHART.md` | 新增 | 故障排查流程图和速查表 |
| `FINAL_SUMMARY.md` | 7.1K | 安装完成总结和验证结果 |
| `INSTALLATION_SUMMARY.md` | 6.7K | 详细的安装过程记录 |
| `QUICK_REFERENCE.md` | 4.0K | 快速参考卡片 |
| `INDEX.md` | 本文件 | 项目文件索引 |

### 🔧 Steering 配置
| 文件名 | 位置 | 说明 |
|--------|------|------|
| `chinese-documentation.md` | `.kiro/steering/` | 中文文档规范配置 |

---

## 📖 文档阅读顺序

### 新用户（首次安装）
1. **README.md** - 了解项目概述和前置要求
2. **install-karpenter.sh** - 查看安装脚本（可选）
3. 执行安装脚本
4. **FINAL_SUMMARY.md** - 查看安装结果
5. **QUICK_REFERENCE.md** - 保存为日常参考

### 已安装用户（日常使用）
1. **QUICK_REFERENCE.md** - 快速查找常用命令
2. **README.md** - 查看故障排查章节（如需要）
3. **verify-karpenter.sh** - 定期运行验证

### 问题排查
1. **README.md** - 故障排查章节
2. **FINAL_SUMMARY.md** - 已知问题和解决方案
3. **verify-karpenter.sh** - 运行诊断
4. **fix-karpenter-issues.sh** - 修复常见问题

---

## 🎯 快速开始

### 1. 安装 Karpenter
```bash
# 赋予执行权限
chmod +x install-karpenter.sh

# 执行安装
./install-karpenter.sh
```

### 2. 应用配置
```bash
# 创建 NodePool 和 EC2NodeClass
kubectl apply -f karpenter-nodepool.yaml
```

### 3. 测试自动扩展
```bash
# 部署测试应用
kubectl apply -f test-deployment.yaml

# 扩展副本数
kubectl scale deployment inflate --replicas=3

# 观察节点创建
kubectl get nodes -w
```

### 4. 验证安装
```bash
# 运行验证脚本
./verify-karpenter.sh
```

---

## 📝 脚本使用说明

### install-karpenter.sh
**用途**: 自动化安装 Karpenter 到现有 EKS 集群

**执行前检查**:
- AWS CLI 已配置
- kubectl 已连接到目标集群
- 具有足够的 IAM 权限

**执行步骤**:
1. 创建 IAM 角色和策略
2. 标记子网和安全组
3. 安装 Helm Chart
4. 验证安装

**预计时间**: 5-10 分钟

### fix-karpenter-issues.sh
**用途**: 修复常见的 Karpenter 问题

**解决的问题**:
- SQS 队列缺失
- IAM 权限不足
- EventBridge 规则配置

**执行时机**:
- 日志中出现 SQS 错误
- 日志中出现 IAM 权限错误
- Spot 中断处理不工作

**预计时间**: 3-5 分钟

### verify-karpenter.sh
**用途**: 验证 Karpenter 安装和配置

**检查项目**:
- Karpenter Pod 状态
- NodePool 和 EC2NodeClass 状态
- IAM 角色配置
- 子网和安全组标签
- 节点和 NodeClaim 状态

**执行频率**: 
- 安装后立即执行
- 每周定期检查
- 出现问题时诊断

**预计时间**: 1-2 分钟

---

## 🔍 配置文件说明

### karpenter-nodepool.yaml
**包含资源**:
- NodePool: 定义节点池规格和限制
- EC2NodeClass: 定义 AWS EC2 实例配置

**关键配置**:
- 实例类型: c、m、r 系列
- 容量类型: Spot 和按需混合
- 资源限制: 1000 CPU, 1000Gi 内存
- 整合策略: 1 分钟后自动整合
- AMI: Amazon Linux 2023 最新版
- 根卷: 100 GiB gp3 加密

**修改建议**:
- 根据预算调整资源限制
- 根据工作负载选择实例类型
- 根据成本策略调整 Spot/按需比例

### test-deployment.yaml
**用途**: 测试 Karpenter 自动扩展功能

**配置**:
- 镜像: pause 容器（轻量级）
- 资源请求: 1 CPU, 1.5Gi 内存
- 初始副本: 0

**使用方法**:
```bash
# 部署
kubectl apply -f test-deployment.yaml

# 扩展触发自动创建节点
kubectl scale deployment inflate --replicas=5

# 缩减触发自动删除节点
kubectl scale deployment inflate --replicas=0
```

---

## 📊 安装状态

### ✅ 已完成
- [x] Karpenter 安装
- [x] IAM 角色和策略配置
- [x] NodePool 和 EC2NodeClass 创建
- [x] aws-auth ConfigMap 更新
- [x] 自动扩展功能验证
- [x] 节点成功注册到集群
- [x] 完整的中文文档

### ⚠️ 可选配置
- [ ] SQS 中断队列（已创建但未启用）
- [ ] Prometheus 和 Grafana 监控
- [ ] Pod Disruption Budgets
- [ ] 网络策略
- [ ] 自定义告警规则

---

## 🆘 获取帮助

### 查看文档
1. **README.md** - 完整文档和故障排查
2. **FINAL_SUMMARY.md** - 已知问题和解决方案
3. **QUICK_REFERENCE.md** - 常用命令参考

### 运行诊断
```bash
# 运行验证脚本
./verify-karpenter.sh

# 查看 Karpenter 日志
kubectl logs -n kube-system -l app.kubernetes.io/name=karpenter --tail=100
```

### 在线资源
- [Karpenter 官方文档](https://karpenter.sh/)
- [故障排查指南](https://karpenter.sh/docs/troubleshooting/)
- [GitHub Issues](https://github.com/aws/karpenter-provider-aws/issues)
- [Kubernetes Slack #karpenter](https://kubernetes.slack.com/archives/C02SFFZSA2K)

---

## 📅 维护建议

### 每周
- [ ] 运行 `verify-karpenter.sh` 检查状态
- [ ] 查看 Karpenter 日志是否有错误
- [ ] 检查节点和 Pod 分布

### 每月
- [ ] 检查 Karpenter 新版本
- [ ] 审查实例类型分布和成本
- [ ] 更新 AMI 到最新版本
- [ ] 审查 IAM 策略权限

### 每季度
- [ ] 全面审查配置
- [ ] 优化资源限制和实例类型
- [ ] 更新文档
- [ ] 进行灾难恢复演练

---

**项目状态**: ✅ 生产就绪  
**最后更新**: 2025-12-05  
**维护者**: jingamz
