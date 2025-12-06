#!/bin/bash

# Karpenter 问题修复脚本
# 修复 SQS 队列和 IAM 权限问题

set -e

# 颜色输出
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m' # 无颜色

echo -e "${GREEN}=== Karpenter 问题修复脚本 ===${NC}\n"

# 设置环境变量
export CLUSTER_NAME="eks-cluster"
export AWS_REGION="us-east-1"
export AWS_ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)"

# 问题 1: 修复 SQS 队列缺失问题
echo -e "${YELLOW}问题 1: 创建 SQS 队列用于 Spot 实例中断处理${NC}"

QUEUE_NAME="${CLUSTER_NAME}"
echo "队列名称: ${QUEUE_NAME}"

# 检查队列是否已存在
if aws sqs get-queue-url --queue-name "${QUEUE_NAME}" --region "${AWS_REGION}" 2>/dev/null; then
    echo "SQS 队列已存在"
    QUEUE_URL=$(aws sqs get-queue-url --queue-name "${QUEUE_NAME}" --region "${AWS_REGION}" --query 'QueueUrl' --output text)
else
    # 创建 SQS 队列
    echo "创建 SQS 队列..."
    QUEUE_URL=$(aws sqs create-queue \
        --queue-name "${QUEUE_NAME}" \
        --region "${AWS_REGION}" \
        --attributes MessageRetentionPeriod=300,SqsManagedSseEnabled=true \
        --tags "karpenter.sh/discovery=${CLUSTER_NAME}" \
        --query 'QueueUrl' \
        --output text)
    echo "SQS 队列创建成功"
fi

echo "队列 URL: ${QUEUE_URL}"

# 获取队列 ARN
QUEUE_ARN=$(aws sqs get-queue-attributes \
    --queue-url "${QUEUE_URL}" \
    --attribute-names QueueArn \
    --region "${AWS_REGION}" \
    --query 'Attributes.QueueArn' \
    --output text)
echo "队列 ARN: ${QUEUE_ARN}"

# 配置队列策略，允许 EventBridge 发送消息
echo "配置队列策略..."
cat > /tmp/sqs-policy.json <<EOF
{
  "Version": "2012-10-17",
  "Id": "EC2InterruptionPolicy",
  "Statement": [
    {
      "Sid": "AllowEventBridgeToSendMessage",
      "Effect": "Allow",
      "Principal": {
        "Service": ["events.amazonaws.com", "sqs.amazonaws.com"]
      },
      "Action": "sqs:SendMessage",
      "Resource": "${QUEUE_ARN}"
    }
  ]
}
EOF

aws sqs set-queue-attributes \
    --queue-url "${QUEUE_URL}" \
    --attributes "{\"Policy\":\"$(cat /tmp/sqs-policy.json | sed 's/"/\\"/g' | tr -d '\n')\"}" \
    --region "${AWS_REGION}"
echo "队列策略配置完成"

# 创建 EventBridge 规则用于 EC2 Spot 实例中断通知
echo -e "\n${YELLOW}创建 EventBridge 规则...${NC}"

# 规则 1: EC2 Spot 实例中断警告
RULE_NAME_1="${CLUSTER_NAME}-spot-interruption"
if aws events describe-rule --name "${RULE_NAME_1}" --region "${AWS_REGION}" 2>/dev/null; then
    echo "规则 ${RULE_NAME_1} 已存在"
else
    aws events put-rule \
        --name "${RULE_NAME_1}" \
        --event-pattern '{"source":["aws.ec2"],"detail-type":["EC2 Spot Instance Interruption Warning"]}' \
        --state ENABLED \
        --description "Karpenter Spot 实例中断警告" \
        --region "${AWS_REGION}"
    echo "规则 ${RULE_NAME_1} 创建成功"
fi

# 添加目标到规则
aws events put-targets \
    --rule "${RULE_NAME_1}" \
    --targets "Id=1,Arn=${QUEUE_ARN}" \
    --region "${AWS_REGION}" 2>/dev/null || echo "目标已存在"

# 规则 2: EC2 实例重新平衡建议
RULE_NAME_2="${CLUSTER_NAME}-rebalance-recommendation"
if aws events describe-rule --name "${RULE_NAME_2}" --region "${AWS_REGION}" 2>/dev/null; then
    echo "规则 ${RULE_NAME_2} 已存在"
else
    aws events put-rule \
        --name "${RULE_NAME_2}" \
        --event-pattern '{"source":["aws.ec2"],"detail-type":["EC2 Instance Rebalance Recommendation"]}' \
        --state ENABLED \
        --description "Karpenter 实例重新平衡建议" \
        --region "${AWS_REGION}"
    echo "规则 ${RULE_NAME_2} 创建成功"
fi

aws events put-targets \
    --rule "${RULE_NAME_2}" \
    --targets "Id=1,Arn=${QUEUE_ARN}" \
    --region "${AWS_REGION}" 2>/dev/null || echo "目标已存在"

# 规则 3: EC2 实例状态变更通知
RULE_NAME_3="${CLUSTER_NAME}-instance-state-change"
if aws events describe-rule --name "${RULE_NAME_3}" --region "${AWS_REGION}" 2>/dev/null; then
    echo "规则 ${RULE_NAME_3} 已存在"
else
    aws events put-rule \
        --name "${RULE_NAME_3}" \
        --event-pattern '{"source":["aws.ec2"],"detail-type":["EC2 Instance State-change Notification"]}' \
        --state ENABLED \
        --description "Karpenter 实例状态变更通知" \
        --region "${AWS_REGION}"
    echo "规则 ${RULE_NAME_3} 创建成功"
fi

aws events put-targets \
    --rule "${RULE_NAME_3}" \
    --targets "Id=1,Arn=${QUEUE_ARN}" \
    --region "${AWS_REGION}" 2>/dev/null || echo "目标已存在"

# 规则 4: 计划维护事件
RULE_NAME_4="${CLUSTER_NAME}-scheduled-change"
if aws events describe-rule --name "${RULE_NAME_4}" --region "${AWS_REGION}" 2>/dev/null; then
    echo "规则 ${RULE_NAME_4} 已存在"
else
    aws events put-rule \
        --name "${RULE_NAME_4}" \
        --event-pattern '{"source":["aws.health"],"detail-type":["AWS Health Event"]}' \
        --state ENABLED \
        --description "Karpenter AWS Health 事件" \
        --region "${AWS_REGION}"
    echo "规则 ${RULE_NAME_4} 创建成功"
fi

aws events put-targets \
    --rule "${RULE_NAME_4}" \
    --targets "Id=1,Arn=${QUEUE_ARN}" \
    --region "${AWS_REGION}" 2>/dev/null || echo "目标已存在"

echo -e "${GREEN}EventBridge 规则配置完成${NC}"

# 问题 2: 修复 IAM ListInstanceProfiles 权限
echo -e "\n${YELLOW}问题 2: 添加 IAM ListInstanceProfiles 权限${NC}"

POLICY_NAME="KarpenterControllerPolicy-${CLUSTER_NAME}"
POLICY_ARN="arn:aws:iam::${AWS_ACCOUNT_ID}:policy/${POLICY_NAME}"

# 获取当前策略版本
CURRENT_VERSION=$(aws iam get-policy --policy-arn "${POLICY_ARN}" --query 'Policy.DefaultVersionId' --output text)
echo "当前策略版本: ${CURRENT_VERSION}"

# 获取当前策略文档
aws iam get-policy-version \
    --policy-arn "${POLICY_ARN}" \
    --version-id "${CURRENT_VERSION}" \
    --query 'PolicyVersion.Document' > /tmp/current-policy.json

# 创建更新后的策略文档
cat > /tmp/updated-policy.json <<EOF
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
      "Resource": "arn:aws:iam::${AWS_ACCOUNT_ID}:role/KarpenterNodeRole-${CLUSTER_NAME}"
    },
    {
      "Sid": "EKSClusterEndpointLookup",
      "Effect": "Allow",
      "Action": "eks:DescribeCluster",
      "Resource": "arn:aws:eks:${AWS_REGION}:${AWS_ACCOUNT_ID}:cluster/${CLUSTER_NAME}"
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
    },
    {
      "Sid": "AllowListInstanceProfiles",
      "Effect": "Allow",
      "Action": "iam:ListInstanceProfiles",
      "Resource": "*"
    },
    {
      "Sid": "AllowSQSAccess",
      "Effect": "Allow",
      "Action": [
        "sqs:GetQueueUrl",
        "sqs:GetQueueAttributes",
        "sqs:ReceiveMessage",
        "sqs:DeleteMessage"
      ],
      "Resource": "${QUEUE_ARN}"
    }
  ]
}
EOF

# 删除旧版本（如果版本数量达到上限）
VERSION_COUNT=$(aws iam list-policy-versions --policy-arn "${POLICY_ARN}" --query 'Versions | length(@)' --output text)
if [ "$VERSION_COUNT" -ge 5 ]; then
    echo "删除最旧的策略版本..."
    OLDEST_VERSION=$(aws iam list-policy-versions \
        --policy-arn "${POLICY_ARN}" \
        --query 'Versions[?IsDefaultVersion==`false`] | sort_by(@, &CreateDate) | [0].VersionId' \
        --output text)
    aws iam delete-policy-version \
        --policy-arn "${POLICY_ARN}" \
        --version-id "${OLDEST_VERSION}"
    echo "已删除版本: ${OLDEST_VERSION}"
fi

# 创建新的策略版本
echo "创建新的策略版本..."
NEW_VERSION=$(aws iam create-policy-version \
    --policy-arn "${POLICY_ARN}" \
    --policy-document file:///tmp/updated-policy.json \
    --set-as-default \
    --query 'PolicyVersion.VersionId' \
    --output text)
echo "新策略版本: ${NEW_VERSION}"

echo -e "${GREEN}IAM 策略更新完成${NC}"

# 重启 Karpenter Pod 以应用新配置
echo -e "\n${YELLOW}重启 Karpenter Pod...${NC}"
kubectl rollout restart deployment karpenter -n kube-system
kubectl rollout status deployment karpenter -n kube-system --timeout=2m

# 清理临时文件
rm -f /tmp/sqs-policy.json /tmp/current-policy.json /tmp/updated-policy.json

echo -e "\n${GREEN}=== 修复完成 ===${NC}"
echo -e "\n${YELLOW}验证修复结果:${NC}"
echo "1. 等待 30 秒让 Karpenter 重新启动..."
sleep 30

echo -e "\n2. 检查 Karpenter 日志（最后 20 行）:"
kubectl logs -n kube-system -l app.kubernetes.io/name=karpenter --tail=20

echo -e "\n${GREEN}修复脚本执行完成！${NC}"
echo -e "\n${YELLOW}提示:${NC}"
echo "- SQS 队列已创建: ${QUEUE_NAME}"
echo "- EventBridge 规则已配置，用于 Spot 实例中断处理"
echo "- IAM 策略已更新，添加了 ListInstanceProfiles 和 SQS 访问权限"
echo "- Karpenter Pod 已重启"
echo ""
echo "如果仍有错误，请运行: kubectl logs -n kube-system -l app.kubernetes.io/name=karpenter --tail=50"
