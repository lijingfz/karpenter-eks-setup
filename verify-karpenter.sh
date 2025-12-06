#!/bin/bash

# Karpenter 验证脚本
# 用于验证 Karpenter 安装和配置是否正确

set -e

# 颜色输出
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m' # 无颜色

echo -e "${GREEN}=== Karpenter 验证脚本 ===${NC}\n"

# 1. 检查 Karpenter Pod 状态
echo -e "${YELLOW}1. 检查 Karpenter Pod 状态${NC}"
kubectl get pods -n kube-system -l app.kubernetes.io/name=karpenter
echo ""

# 2. 检查 Karpenter Deployment
echo -e "${YELLOW}2. 检查 Karpenter Deployment${NC}"
kubectl get deployment -n kube-system karpenter
echo ""

# 3. 检查 NodePool
echo -e "${YELLOW}3. 检查 NodePool${NC}"
kubectl get nodepool
echo ""

# 4. 检查 EC2NodeClass
echo -e "${YELLOW}4. 检查 EC2NodeClass${NC}"
kubectl get ec2nodeclass
echo ""

# 5. 检查 NodeClaim
echo -e "${YELLOW}5. 检查 NodeClaim（Karpenter 创建的节点）${NC}"
kubectl get nodeclaim
echo ""

# 6. 检查所有节点
echo -e "${YELLOW}6. 检查所有节点${NC}"
kubectl get nodes
echo ""

# 7. 检查测试部署
echo -e "${YELLOW}7. 检查测试部署${NC}"
kubectl get deployment inflate 2>/dev/null || echo "测试部署不存在"
kubectl get pods -l app=inflate 2>/dev/null || echo "测试 Pod 不存在"
echo ""

# 8. 查看 Karpenter 最近日志
echo -e "${YELLOW}8. 查看 Karpenter 最近日志（最后 20 行）${NC}"
kubectl logs -n kube-system -l app.kubernetes.io/name=karpenter --tail=20 --since=5m
echo ""

# 9. 检查 IAM 角色
echo -e "${YELLOW}9. 检查 IAM 角色${NC}"
echo "Karpenter 控制器角色:"
aws iam get-role --role-name eks-cluster-karpenter --query 'Role.Arn' --output text 2>/dev/null || echo "角色不存在"
echo ""
echo "Karpenter 节点角色:"
aws iam get-role --role-name KarpenterNodeRole-eks-cluster --query 'Role.Arn' --output text 2>/dev/null || echo "角色不存在"
echo ""

# 10. 检查子网标签
echo -e "${YELLOW}10. 检查子网标签${NC}"
aws ec2 describe-subnets \
  --filters "Name=tag:karpenter.sh/discovery,Values=eks-cluster" \
  --query 'Subnets[*].[SubnetId,AvailabilityZone,Tags[?Key==`Name`].Value|[0]]' \
  --output table
echo ""

# 11. 检查安全组标签
echo -e "${YELLOW}11. 检查安全组标签${NC}"
aws ec2 describe-security-groups \
  --filters "Name=tag:karpenter.sh/discovery,Values=eks-cluster" \
  --query 'SecurityGroups[*].[GroupId,GroupName]' \
  --output table
echo ""

echo -e "${GREEN}=== 验证完成 ===${NC}"
