# Karpenter 架构图解

## 1. 整体架构图

```
┌─────────────────────────────────────────────────────────────────┐
│                        Kubernetes 集群                           │
│                                                                  │
│  ┌────────────────────────────────────────────────────────────┐ │
│  │                    Karpenter Controller                     │ │
│  │                                                              │ │
│  │  ┌──────────────┐  ┌──────────────┐  ┌──────────────┐     │ │
│  │  │ Provisioner  │  │  Disruption  │  │ Interruption │     │ │
│  │  │  Controller  │  │  Controller  │  │  Controller  │     │ │
│  │  └──────┬───────┘  └──────┬───────┘  └──────┬───────┘     │ │
│  │         │                  │                  │             │ │
│  │         └──────────────────┼──────────────────┘             │ │
│  │                            │                                │ │
│  │  ┌─────────────────────────▼──────────────────────────┐    │ │
│  │  │        NodeClaim Lifecycle Controller              │    │ │
│  │  └─────────────────────────┬──────────────────────────┘    │ │
│  └────────────────────────────┼─────────────────────────────┘ │
│                                │                                │
│  ┌─────────────────────────────▼──────────────────────────┐    │
│  │              Kubernetes API Server                      │    │
│  │                                                          │    │
│  │  ┌──────────┐  ┌──────────┐  ┌──────────┐             │    │
│  │  │ NodePool │  │EC2Node   │  │NodeClaim │             │    │
│  │  │   CRD    │  │Class CRD │  │   CRD    │             │    │
│  │  └──────────┘  └──────────┘  └──────────┘             │    │
│  └─────────────────────────────────────────────────────────┘    │
│                                                                  │
│  ┌─────────────────────────────────────────────────────────┐    │
│  │                    Worker Nodes                          │    │
│  │  ┌──────────┐  ┌──────────┐  ┌──────────┐              │    │
│  │  │  Node 1  │  │  Node 2  │  │  Node 3  │              │    │
│  │  │ (原有)   │  │ (原有)   │  │(Karpenter)│              │    │
│  │  └──────────┘  └──────────┘  └──────────┘              │    │
│  └─────────────────────────────────────────────────────────┘    │
└──────────────────────────┬───────────────────────────────────────┘
                           │
                           │ AWS API 调用
                           │
┌──────────────────────────▼───────────────────────────────────────┐
│                         AWS 云服务                                │
│                                                                   │
│  ┌──────────┐  ┌──────────┐  ┌──────────┐  ┌──────────┐        │
│  │   EC2    │  │   IAM    │  │   SQS    │  │EventBridge│       │
│  │          │  │          │  │          │  │          │        │
│  │ 创建实例  │  │ 权限管理  │  │ 中断队列  │  │ 事件路由  │        │
│  └──────────┘  └──────────┘  └──────────┘  └──────────┘        │
│                                                                   │
│  ┌──────────┐  ┌──────────┐  ┌──────────┐                      │
│  │   VPC    │  │   SSM    │  │ Pricing  │                      │
│  │          │  │          │  │          │                      │
│  │ 网络配置  │  │ AMI 参数  │  │ 价格信息  │                      │
│  └──────────┘  └──────────┘  └──────────┘                      │
└───────────────────────────────────────────────────────────────────┘
```

## 2. 自动扩展流程图

```
用户创建 Deployment
        │
        ▼
┌───────────────────┐
│  Pod 进入 Pending  │
│   (无法调度)       │
└─────────┬─────────┘
          │
          ▼
┌─────────────────────────────────────────────────────────┐
│         Karpenter Provisioner Controller                │
│                                                          │
│  1. 监听 Pending Pod 事件                                │
│  2. 分析 Pod 资源需求                                    │
│     - CPU: 1 core                                       │
│     - Memory: 1.5 GiB                                   │
│     - 标签、亲和性、容忍度                               │
│                                                          │
│  3. 查找匹配的 NodePool                                  │
│     - 检查 requirements                                 │
│     - 检查 limits                                       │
│                                                          │
│  4. 计算最优实例类型                                     │
│     - 过滤：c、m、r 系列，第 3 代+                       │
│     - 评分：资源利用率、价格、可用性                     │
│     - 结果：["c5a.xlarge", "c5.xlarge", ...]           │
└─────────┬───────────────────────────────────────────────┘
          │
          ▼
┌─────────────────────┐
│  创建 NodeClaim      │
│                     │
│  name: default-xxx  │
│  type: c5a.xlarge   │
│  capacity: spot     │
│  zone: us-east-1a   │
└─────────┬───────────┘
          │
          ▼
┌─────────────────────────────────────────────────────────┐
│      NodeClaim Lifecycle Controller                     │
│                                                          │
│  1. 读取 EC2NodeClass 配置                               │
│     - AMI: 从 SSM 获取最新 AL2023 AMI                    │
│     - 子网: 通过标签发现                                 │
│     - 安全组: 通过标签发现                               │
│     - IAM 角色: KarpenterNodeRole-eks-cluster           │
│                                                          │
│  2. 调用 EC2 RunInstances API                           │
│     - 实例类型: c5a.xlarge                              │
│     - AMI: ami-02382489c95ee1382                        │
│     - 子网: subnet-06bd15a3a55a71c41                    │
│     - 安全组: sg-0b271589c079c5853                      │
│     - IAM 实例配置文件: 自动创建                         │
│     - 用户数据: EKS bootstrap 脚本                       │
│     - 标签: karpenter.sh/nodepool=default               │
└─────────┬───────────────────────────────────────────────┘
          │
          ▼
┌─────────────────────┐
│  EC2 实例启动        │
│                     │
│  1. 实例启动 (30s)  │
│  2. 执行用户数据     │
│  3. kubelet 启动    │
│  4. 连接 API Server │
└─────────┬───────────┘
          │
          ▼
┌─────────────────────┐
│  节点注册到集群      │
│                     │
│  1. 检查 aws-auth   │
│  2. 验证 IAM 角色   │
│  3. 创建 Node 对象  │
│  4. 状态: Ready     │
└─────────┬───────────┘
          │
          ▼
┌─────────────────────┐
│  Pod 调度到新节点    │
│                     │
│  1. Scheduler 发现  │
│  2. 绑定到节点       │
│  3. kubelet 拉取镜像│
│  4. 启动容器         │
│  5. Pod Running     │
└─────────────────────┘
```

## 3. 自动缩减流程图

```
┌─────────────────────────────────────────────────────────┐
│         Karpenter Disruption Controller                 │
│              (持续运行，每 10 秒评估一次)                 │
└─────────┬───────────────────────────────────────────────┘
          │
          ▼
┌─────────────────────┐
│  扫描所有节点        │
│                     │
│  Node 1: 80% 利用率 │
│  Node 2: 75% 利用率 │
│  Node 3: 5% 利用率  │◄─── 低利用率节点
└─────────┬───────────┘
          │
          ▼
┌─────────────────────────────────────────────────────────┐
│  评估 Node 3 是否可以整合                                │
│                                                          │
│  1. 检查节点上的 Pod                                     │
│     - Pod A: 100m CPU, 128Mi 内存                       │
│     - Pod B: 50m CPU, 64Mi 内存                         │
│                                                          │
│  2. 模拟重新调度                                         │
│     - Node 1 剩余: 200m CPU, 512Mi 内存 ✓               │
│     - Node 2 剩余: 300m CPU, 1Gi 内存 ✓                 │
│     - 结论: 可以重新调度                                 │
│                                                          │
│  3. 检查约束                                             │
│     - PodDisruptionBudget: 未违反 ✓                     │
│     - Pod 亲和性: 未违反 ✓                               │
│     - 节点亲和性: 未违反 ✓                               │
│                                                          │
│  4. 检查等待时间                                         │
│     - consolidateAfter: 1m                              │
│     - 节点空闲时间: 2m ✓                                 │
│     - 结论: 可以删除                                     │
└─────────┬───────────────────────────────────────────────┘
          │
          ▼
┌─────────────────────┐
│  标记节点不可调度    │
│  (kubectl cordon)   │
└─────────┬───────────┘
          │
          ▼
┌─────────────────────┐
│  驱逐 Pod            │
│  (kubectl drain)    │
│                     │
│  1. 删除 Pod A      │
│  2. 删除 Pod B      │
│  3. 等待 Pod 在其他 │
│     节点启动         │
└─────────┬───────────┘
          │
          ▼
┌─────────────────────┐
│  删除 NodeClaim      │
└─────────┬───────────┘
          │
          ▼
┌─────────────────────┐
│  终止 EC2 实例       │
│                     │
│  1. 调用 EC2 API    │
│  2. 实例终止         │
│  3. 删除 Node 对象  │
└─────────────────────┘
```

## 4. Feature Gates 问题流程图

```
Helm Install 命令
        │
        ▼
┌───────────────────────────────────────────────────────┐
│  Helm Chart 处理                                       │
│                                                        │
│  用户输入:                                             │
│    --set settings.clusterName=eks-cluster            │
│    --set settings.interruptionQueue=eks-cluster      │
│                                                        │
│  Chart 内部逻辑:                                       │
│    if .Values.settings.featureGates.staticCapacity   │
│       FEATURE_GATES=StaticCapacity=true              │
│    else                                               │
│       FEATURE_GATES=StaticCapacity=                  │◄─ 问题！空值
│    endif                                              │
└─────────┬─────────────────────────────────────────────┘
          │
          ▼
┌───────────────────────────────────────────────────────┐
│  Karpenter Pod 启动                                    │
│                                                        │
│  环境变量:                                             │
│    FEATURE_GATES=StaticCapacity=                      │
│                                                        │
│  代码执行:                                             │
│    func parseFeatureGates(env string) {               │
│        parts := strings.Split(env, "=")              │
│        // parts = ["StaticCapacity", ""]             │
│                                                        │
│        value := parts[1]  // value = ""              │
│        enabled, err := strconv.ParseBool(value)      │
│        // err: parsing "": invalid syntax            │
│                                                        │
│        if err != nil {                                │
│            panic(err)  ◄─────────────────────────── 崩溃！
│        }                                              │
│    }                                                  │
└─────────┬─────────────────────────────────────────────┘
          │
          ▼
┌───────────────────────────────────────────────────────┐
│  Pod 状态: CrashLoopBackOff                            │
│                                                        │
│  日志:                                                 │
│    panic: parsing feature gates,                     │
│    invalid value of StaticCapacity: ,                │
│    err: strconv.ParseBool: parsing "": invalid syntax│
└───────────────────────────────────────────────────────┘

修复方案
        │
        ▼
┌───────────────────────────────────────────────────────┐
│  Helm Upgrade 命令                                     │
│                                                        │
│  用户输入:                                             │
│    --set settings.featureGates.staticCapacity=false  │◄─ 显式设置
│    --reuse-values                                     │
│                                                        │
│  Chart 处理:                                           │
│    FEATURE_GATES=StaticCapacity=false                │◄─ 正确的值
└─────────┬─────────────────────────────────────────────┘
          │
          ▼
┌───────────────────────────────────────────────────────┐
│  Karpenter Pod 重启                                    │
│                                                        │
│  环境变量:                                             │
│    FEATURE_GATES=StaticCapacity=false                │
│                                                        │
│  代码执行:                                             │
│    value := "false"                                   │
│    enabled, err := strconv.ParseBool("false")        │
│    // enabled = false, err = nil                     │
│                                                        │
│    // 成功解析！                                       │
└─────────┬─────────────────────────────────────────────┘
          │
          ▼
┌───────────────────────────────────────────────────────┐
│  Pod 状态: Running                                     │
│                                                        │
│  日志:                                                 │
│    INFO: Starting Karpenter controller                │
│    INFO: Feature gates: StaticCapacity=false          │
│    INFO: Controller started successfully              │
└───────────────────────────────────────────────────────┘
```

## 5. IAM 权限流程图

```
┌─────────────────────────────────────────────────────────┐
│                  Karpenter Controller                   │
│                                                          │
│  ServiceAccount: karpenter                              │
│  Namespace: kube-system                                 │
│                                                          │
│  Annotation:                                            │
│    eks.amazonaws.com/role-arn:                         │
│      arn:aws:iam::xxx:role/eks-cluster-karpenter       │
└─────────┬───────────────────────────────────────────────┘
          │
          │ IRSA (IAM Roles for Service Accounts)
          │
          ▼
┌─────────────────────────────────────────────────────────┐
│         IAM 角色: eks-cluster-karpenter                  │
│                                                          │
│  信任策略:                                               │
│    允许 OIDC Provider 假设此角色                         │
│    条件: ServiceAccount = kube-system:karpenter         │
│                                                          │
│  附加策略: KarpenterControllerPolicy-eks-cluster        │
└─────────┬───────────────────────────────────────────────┘
          │
          ▼
┌─────────────────────────────────────────────────────────┐
│      KarpenterControllerPolicy-eks-cluster              │
│                                                          │
│  权限:                                                   │
│    ✓ ec2:RunInstances          - 创建实例               │
│    ✓ ec2:TerminateInstances    - 终止实例               │
│    ✓ ec2:DescribeInstances     - 查询实例               │
│    ✓ ec2:DescribeSubnets       - 查询子网               │
│    ✓ ec2:DescribeSecurityGroups- 查询安全组             │
│    ✓ ec2:CreateTags            - 创建标签               │
│    ✓ iam:PassRole              - 传递节点角色            │
│    ✓ iam:CreateInstanceProfile - 创建实例配置文件        │
│    ✓ iam:GetInstanceProfile    - 获取实例配置文件        │
│    ✓ eks:DescribeCluster       - 查询集群信息            │
│    ✓ ssm:GetParameter          - 获取 AMI 参数          │
│    ✓ pricing:GetProducts       - 获取价格信息            │
└─────────────────────────────────────────────────────────┘

创建节点时
        │
        ▼
┌─────────────────────────────────────────────────────────┐
│              EC2 实例                                    │
│                                                          │
│  IAM 实例配置文件: (自动创建)                            │
│    karpenter-eks-cluster-xxx                            │
│                                                          │
│  关联 IAM 角色: KarpenterNodeRole-eks-cluster           │
└─────────┬───────────────────────────────────────────────┘
          │
          ▼
┌─────────────────────────────────────────────────────────┐
│       IAM 角色: KarpenterNodeRole-eks-cluster            │
│                                                          │
│  信任策略:                                               │
│    允许 EC2 服务假设此角色                               │
│                                                          │
│  附加策略:                                               │
│    ✓ AmazonEKSWorkerNodePolicy                          │
│    ✓ AmazonEKS_CNI_Policy                               │
│    ✓ AmazonEC2ContainerRegistryReadOnly                 │
│    ✓ AmazonSSMManagedInstanceCore                       │
└─────────────────────────────────────────────────────────┘
```

---

**提示**: 这些图表使用 ASCII 艺术绘制，可以在任何文本编辑器中查看。
