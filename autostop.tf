# stops the lab 48 hours after the last apply; apply again to push it back
locals {
  autostop_at = "at(${formatdate("YYYY-MM-DD'T'hh:mm:ss", timeadd(timestamp(), "48h"))})"
}

resource "aws_iam_role" "autostop" {
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action    = "sts:AssumeRole"
      Principal = { Service = "scheduler.amazonaws.com" }
      Effect    = "Allow"
    }]
  })
}

resource "aws_iam_role_policy" "autostop" {
  role = aws_iam_role.autostop.name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action   = "ssm:StartAutomationExecution"
        Resource = ["arn:aws:ssm:*::document/AWS-StopEC2Instance", "arn:aws:ssm:*:*:automation-execution/*"]
        Effect   = "Allow"
      },
      {
        Action   = ["tag:GetResources", "ec2:DescribeInstanceStatus"]
        Resource = "*"
        Effect   = "Allow"
      },
      {
        Action    = ["ec2:StopInstances", "eks:UpdateNodegroupConfig", "rds:StopDBInstance"]
        Resource  = "*"
        Effect    = "Allow"
        Condition = { StringEquals = { "aws:ResourceTag/Stack" = local.stack } }
      },
    ]
  })
}

resource "aws_scheduler_schedule" "autostop" {
  schedule_expression = local.autostop_at

  flexible_time_window {
    mode = "OFF"
  }

  target {
    arn      = "arn:aws:scheduler:::aws-sdk:ssm:startAutomationExecution"
    role_arn = aws_iam_role.autostop.arn
    input = jsonencode({
      DocumentName        = "AWS-StopEC2Instance"
      TargetParameterName = "InstanceId"
      Targets             = [{ Key = "tag:Stack", Values = [local.stack] }]
    })
  }
}

# eks replaces a stopped node, so the node group is scaled to zero; the control plane keeps billing
resource "aws_scheduler_schedule" "autostop_eks" {
  count               = var.enable_eks ? 1 : 0
  schedule_expression = local.autostop_at

  flexible_time_window {
    mode = "OFF"
  }

  target {
    arn      = "arn:aws:scheduler:::aws-sdk:eks:updateNodegroupConfig"
    role_arn = aws_iam_role.autostop.arn
    input = jsonencode({
      ClusterName   = module.eks[0].cluster_name
      NodegroupName = split(":", module.eks[0].eks_managed_node_groups["spot"].node_group_id)[1]
      ScalingConfig = { DesiredSize = 0 }
    })
  }
}

# aws starts a stopped database again after 7 days
resource "aws_scheduler_schedule" "autostop_postgres" {
  count               = var.enable_postgres ? 1 : 0
  schedule_expression = local.autostop_at

  flexible_time_window {
    mode = "OFF"
  }

  target {
    arn      = "arn:aws:scheduler:::aws-sdk:rds:stopDBInstance"
    role_arn = aws_iam_role.autostop.arn
    input = jsonencode({
      DbInstanceIdentifier = aws_db_instance.postgres[0].identifier
    })
  }
}
