#!/bin/bash

# Karpenter 安装脚本
# 用于在现有 EKS 集群上安装 Karpenter

set -e

# 颜色输出
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m' # 无颜色

echo -e "${GREEN}=== Karpenter 安装脚本 ===${NC}"

# 1. 设置环境变量
echo -e "${YELLOW}步骤 1: 设置环境变量${NC}"
export KARPENTER_NAMESPACE="kube-system"
export KARPENTER_VERSION="1.8.0"
export K8S_VERSION="1.34"
export AWS_PARTITION="aws"
export CLUSTER_NAME="eks-cluster"
export AWS_REGION="us-east-1"
export AWS_ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)"
export OIDC_ENDPOINT="$(aws eks describe-cluster --name ${CLUSTER_NAME} --region ${AWS_REGION} \
    --query "cluster.identity.oidc.issuer" --output text)"
export KARPENTER_IAM_ROLE_ARN="arn:${AWS_PARTITION}:iam::${AWS_ACCOUNT_ID}:role/${CLUSTER_NAME}-karpenter"

echo "集群名称: ${CLUSTER_NAME}"
echo "AWS 区域: ${AWS_REGION}"
echo "AWS 账户: ${AWS_ACCOUNT_ID}"
echo "Karpenter 版本: ${KARPENTER_VERSION}"

# 2. 创建 Karpenter IAM 角色
echo -e "\n${YELLOW}步骤 2: 创建 Karpenter IAM 角色${NC}"

# 创建信任策略文档
cat > karpenter-trust-policy.json <<EOF
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Principal": {
        "Federated": "arn:${AWS_PARTITION}:iam::${AWS_ACCOUNT_ID}:oidc-provider/${OIDC_ENDPOINT#*//}"
      },
      "Action": "sts:AssumeRoleWithWebIdentity",
      "Condition": {
        "StringEquals": {
          "${OIDC_ENDPOINT#*//}:aud": "sts.amazonaws.com",
          "${OIDC_ENDPOINT#*//}:sub": "system:serviceaccount:${KARPENTER_NAMESPACE}:karpenter"
        }
      }
    }
  ]
}
EOF

# 创建 IAM 角色
if aws iam get-role --role-name "${CLUSTER_NAME}-karpenter" 2>/dev/null; then
    echo "IAM 角色已存在，跳过创建"
else
    aws iam create-role --role-name "${CLUSTER_NAME}-karpenter" \
        --assume-role-policy-document file://karpenter-trust-policy.json \
        --description "Karpenter IAM role for ${CLUSTER_NAME}"
    echo "IAM 角色创建成功"
fi

# 3. 附加 IAM 策略
echo -e "\n${YELLOW}步骤 3: 附加 IAM 策略${NC}"

# 创建 Karpenter 控制器策略
cat > karpenter-controller-policy.json <<EOF
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "Karpenter",
      "Effect": "Allow",
      "Action": [
        "ssm:GetParameter",
        "ec2:DescribeImages",
        "ec2:RunInstances",
        "ec2:DescribeSubnets",
        "ec2:DescribeSecurityGroups",
        "ec2:DescribeLaunchTemplates",
        "ec2:DescribeInstances",
        "ec2:DescribeInstanceTypes",
        "ec2:DescribeInstanceTypeOfferings",
        "ec2:DescribeAvailabilityZones",
        "ec2:DeleteLaunchTemplate",
        "ec2:CreateTags",
        "ec2:CreateLaunchTemplate",
        "ec2:CreateFleet",
        "ec2:DescribeSpotPriceHistory",
        "pricing:GetProducts"
      ],
      "Resource": "*"
    },
    {
      "Sid": "ConditionalEC2Termination",
      "Effect": "Allow",
      "Action": [
        "ec2:TerminateInstances"
      ],
      "Resource": "*",
      "Condition": {
        "StringLike": {
          "ec2:ResourceTag/karpenter.sh/nodepool": "*"
        }
      }
    },
    {
      "Sid": "PassNodeIAMRole",
      "Effect": "Allow",
      "Action": "iam:PassRole",
      "Resource": "arn:${AWS_PARTITION}:iam::${AWS_ACCOUNT_ID}:role/KarpenterNodeRole-${CLUSTER_NAME}"
    },
    {
      "Sid": "EKSClusterEndpointLookup",
      "Effect": "Allow",
      "Action": "eks:DescribeCluster",
      "Resource": "arn:${AWS_PARTITION}:eks:${AWS_REGION}:${AWS_ACCOUNT_ID}:cluster/${CLUSTER_NAME}"
    },
    {
      "Sid": "AllowScopedInstanceProfileCreationActions",
      "Effect": "Allow",
      "Action": [
        "iam:CreateInstanceProfile"
      ],
      "Resource": "*",
      "Condition": {
        "StringEquals": {
          "aws:RequestedRegion": "${AWS_REGION}"
        },
        "StringLike": {
          "aws:RequestTag/kubernetes.io/cluster/${CLUSTER_NAME}": "*",
          "aws:RequestTag/topology.kubernetes.io/region": "*"
        }
      }
    },
    {
      "Sid": "AllowScopedInstanceProfileTagActions",
      "Effect": "Allow",
      "Action": [
        "iam:TagInstanceProfile",
        "iam:AddRoleToInstanceProfile",
        "iam:RemoveRoleFromInstanceProfile",
        "iam:DeleteInstanceProfile"
      ],
      "Resource": "*",
      "Condition": {
        "StringEquals": {
          "aws:ResourceTag/kubernetes.io/cluster/${CLUSTER_NAME}": "owned",
          "aws:RequestedRegion": "${AWS_REGION}"
        }
      }
    },
    {
      "Sid": "AllowInstanceProfileReadActions",
      "Effect": "Allow",
      "Action": "iam:GetInstanceProfile",
      "Resource": "*"
    }
  ]
}
EOF

# 创建或更新策略
POLICY_ARN="arn:${AWS_PARTITION}:iam::${AWS_ACCOUNT_ID}:policy/KarpenterControllerPolicy-${CLUSTER_NAME}"
if aws iam get-policy --policy-arn "${POLICY_ARN}" 2>/dev/null; then
    echo "策略已存在，更新策略版本"
    aws iam create-policy-version --policy-arn "${POLICY_ARN}" \
        --policy-document file://karpenter-controller-policy.json \
        --set-as-default
else
    aws iam create-policy --policy-name "KarpenterControllerPolicy-${CLUSTER_NAME}" \
        --policy-document file://karpenter-controller-policy.json
    echo "策略创建成功"
fi

# 附加策略到角色
aws iam attach-role-policy --role-name "${CLUSTER_NAME}-karpenter" \
    --policy-arn "${POLICY_ARN}" 2>/dev/null || echo "策略已附加"

# 4. 创建 Karpenter 节点 IAM 角色
echo -e "\n${YELLOW}步骤 4: 创建 Karpenter 节点 IAM 角色${NC}"

# 创建节点信任策略
cat > node-trust-policy.json <<EOF
{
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
EOF

# 创建节点 IAM 角色
if aws iam get-role --role-name "KarpenterNodeRole-${CLUSTER_NAME}" 2>/dev/null; then
    echo "节点 IAM 角色已存在"
else
    aws iam create-role --role-name "KarpenterNodeRole-${CLUSTER_NAME}" \
        --assume-role-policy-document file://node-trust-policy.json
    echo "节点 IAM 角色创建成功"
fi

# 附加必要的策略到节点角色
aws iam attach-role-policy --role-name "KarpenterNodeRole-${CLUSTER_NAME}" \
    --policy-arn "arn:${AWS_PARTITION}:iam::aws:policy/AmazonEKSWorkerNodePolicy" 2>/dev/null || true
aws iam attach-role-policy --role-name "KarpenterNodeRole-${CLUSTER_NAME}" \
    --policy-arn "arn:${AWS_PARTITION}:iam::aws:policy/AmazonEKS_CNI_Policy" 2>/dev/null || true
aws iam attach-role-policy --role-name "KarpenterNodeRole-${CLUSTER_NAME}" \
    --policy-arn "arn:${AWS_PARTITION}:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly" 2>/dev/null || true
aws iam attach-role-policy --role-name "KarpenterNodeRole-${CLUSTER_NAME}" \
    --policy-arn "arn:${AWS_PARTITION}:iam::aws:policy/AmazonSSMManagedInstanceCore" 2>/dev/null || true

# 5. 更新 aws-auth ConfigMap
echo -e "\n${YELLOW}步骤 5: 更新 aws-auth ConfigMap${NC}"
kubectl get configmap aws-auth -n kube-system -o yaml > aws-auth-backup.yaml
echo "已备份 aws-auth ConfigMap 到 aws-auth-backup.yaml"

# 6. 标记子网和安全组
echo -e "\n${YELLOW}步骤 6: 标记子网和安全组${NC}"
echo "正在获取集群资源..."

# 获取 VPC ID
VPC_ID=$(aws eks describe-cluster --name ${CLUSTER_NAME} --region ${AWS_REGION} \
    --query "cluster.resourcesVpcConfig.vpcId" --output text)
echo "VPC ID: ${VPC_ID}"

# 标记子网
SUBNET_IDS=$(aws eks describe-cluster --name ${CLUSTER_NAME} --region ${AWS_REGION} \
    --query "cluster.resourcesVpcConfig.subnetIds[]" --output text)
for subnet in ${SUBNET_IDS}; do
    aws ec2 create-tags --resources ${subnet} \
        --tags Key=karpenter.sh/discovery,Value=${CLUSTER_NAME} \
        --region ${AWS_REGION}
    echo "已标记子网: ${subnet}"
done

# 标记安全组
SECURITY_GROUP_ID=$(aws eks describe-cluster --name ${CLUSTER_NAME} --region ${AWS_REGION} \
    --query "cluster.resourcesVpcConfig.clusterSecurityGroupId" --output text)
aws ec2 create-tags --resources ${SECURITY_GROUP_ID} \
    --tags Key=karpenter.sh/discovery,Value=${CLUSTER_NAME} \
    --region ${AWS_REGION}
echo "已标记安全组: ${SECURITY_GROUP_ID}"

# 7. 安装 Karpenter Helm Chart
echo -e "\n${YELLOW}步骤 7: 安装 Karpenter Helm Chart${NC}"

# 登出 Helm OCI 注册表（如果需要）
helm registry logout public.ecr.aws 2>/dev/null || true

# 安装 Karpenter
helm upgrade --install karpenter oci://public.ecr.aws/karpenter/karpenter \
    --version "${KARPENTER_VERSION}" \
    --namespace "${KARPENTER_NAMESPACE}" \
    --create-namespace \
    --set "settings.clusterName=${CLUSTER_NAME}" \
    --set "settings.interruptionQueue=${CLUSTER_NAME}" \
    --set controller.resources.requests.cpu=1 \
    --set controller.resources.requests.memory=1Gi \
    --set controller.resources.limits.cpu=1 \
    --set controller.resources.limits.memory=1Gi \
    --set "serviceAccount.annotations.eks\.amazonaws\.com/role-arn=${KARPENTER_IAM_ROLE_ARN}" \
    --wait

echo -e "\n${GREEN}Karpenter 安装完成！${NC}"

# 8. 验证安装
echo -e "\n${YELLOW}步骤 8: 验证安装${NC}"
kubectl get pods -n ${KARPENTER_NAMESPACE} -l app.kubernetes.io/name=karpenter
kubectl get deployment -n ${KARPENTER_NAMESPACE} -l app.kubernetes.io/name=karpenter

# 清理临时文件
rm -f karpenter-trust-policy.json karpenter-controller-policy.json node-trust-policy.json

echo -e "\n${GREEN}=== 安装完成 ===${NC}"
echo -e "下一步: 创建 NodePool 和 EC2NodeClass 资源"
