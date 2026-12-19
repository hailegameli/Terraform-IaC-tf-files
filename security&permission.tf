# ----------------------------------------
# DATA SOURCES
# ----------------------------------------
data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

# ----------------------------------------
# KMS KEYS
# ----------------------------------------
resource "aws_kms_key" "secrets" {
  description             = "KMS key for Secrets Manager"
  deletion_window_in_days = 30
  enable_key_rotation     = true

  tags = { Name = "secrets-kms-key", Terraform = "true", Environment = "production" }
}

resource "aws_kms_alias" "secrets" {
  name          = "alias/secrets-manager-key"
  target_key_id = aws_kms_key.secrets.key_id
}

resource "aws_kms_key" "rds" {
  description             = "KMS key for RDS encryption"
  deletion_window_in_days = 30
  enable_key_rotation     = true

  tags = { Name = "rds-kms-key", Terraform = "true", Environment = "production" }
}

resource "aws_kms_alias" "rds" {
  name          = "alias/rds-encryption-key"
  target_key_id = aws_kms_key.rds.key_id
}

resource "aws_kms_key" "s3" {
  description             = "KMS key for S3 encryption"
  deletion_window_in_days = 30
  enable_key_rotation     = true

  tags = { Name = "s3-kms-key", Terraform = "true", Environment = "production" }
}

resource "aws_kms_alias" "s3" {
  name          = "alias/s3-encryption-key"
  target_key_id = aws_kms_key.s3.key_id
}

# ----------------------------------------
# SECRETS MANAGER
# ----------------------------------------
resource "aws_secretsmanager_secret" "mysql" {
  name       = "production/mysql/credentials"
  kms_key_id = aws_kms_key.secrets.arn

  tags = { Terraform = "true", Environment = "production" }
}

resource "aws_secretsmanager_secret_version" "mysql" {
  secret_id = aws_secretsmanager_secret.mysql.id
  secret_string = jsonencode({
    username = "admin"
    password = "ChangeMe123!"
    host     = aws_db_instance.mysql.address
    port     = 3306
    dbname   = "appdb"
  })
}

resource "aws_secretsmanager_secret" "postgres" {
  name       = "production/postgres/credentials"
  kms_key_id = aws_kms_key.secrets.arn

  tags = { Terraform = "true", Environment = "production" }
}

resource "aws_secretsmanager_secret_version" "postgres" {
  secret_id = aws_secretsmanager_secret.postgres.id
  secret_string = jsonencode({
    username = "admin"
    password = "ChangeMe123!"
    host     = aws_db_instance.postgres.address
    port     = 5432
    dbname   = "appdb"
  })
}

resource "aws_secretsmanager_secret" "app" {
  name       = "production/app/config"
  kms_key_id = aws_kms_key.secrets.arn

  tags = { Terraform = "true", Environment = "production" }
}

resource "aws_secretsmanager_secret_version" "app" {
  secret_id = aws_secretsmanager_secret.app.id
  secret_string = jsonencode({
    app_key = "replace-with-real-app-secret"
  })
}

# ----------------------------------------
# IAM POLICIES
# ----------------------------------------
resource "aws_iam_policy" "secrets_read" {
  name        = "SecretsManagerReadPolicy"
  description = "Allow reading production secrets from Secrets Manager"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "secretsmanager:GetSecretValue",
          "secretsmanager:DescribeSecret"
        ]
        Resource = [
          aws_secretsmanager_secret.mysql.arn,
          aws_secretsmanager_secret.postgres.arn,
          aws_secretsmanager_secret.app.arn
        ]
      },
      {
        Effect   = "Allow"
        Action   = ["kms:Decrypt"]
        Resource = [aws_kms_key.secrets.arn]
      }
    ]
  })
}

resource "aws_iam_policy" "cloudwatch_logs" {
  name        = "CloudWatchLogsPolicy"
  description = "Allow writing logs to CloudWatch"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = [
        "logs:CreateLogGroup",
        "logs:CreateLogStream",
        "logs:PutLogEvents",
        "logs:DescribeLogStreams"
      ]
      Resource = "arn:aws:logs:${data.aws_region.current.region}:${data.aws_caller_identity.current.account_id}:*"
    }]
  })
}

resource "aws_iam_policy" "s3_app_access" {
  name        = "S3AppAccessPolicy"
  description = "Allow app instances to read/write app S3 bucket"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "s3:GetObject",
          "s3:PutObject",
          "s3:DeleteObject",
          "s3:ListBucket"
        ]
        Resource = [
          "arn:aws:s3:::${data.aws_caller_identity.current.account_id}-app-assets",
          "arn:aws:s3:::${data.aws_caller_identity.current.account_id}-app-assets/*"
        ]
      },
      {
        Effect   = "Allow"
        Action   = ["kms:GenerateDataKey", "kms:Decrypt"]
        Resource = [aws_kms_key.s3.arn]
      }
    ]
  })
}

resource "aws_iam_policy" "ssm_access" {
  name        = "SSMSessionManagerPolicy"
  description = "Allow SSM Session Manager access for EC2 instances"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = [
        "ssm:UpdateInstanceInformation",
        "ssmmessages:CreateControlChannel",
        "ssmmessages:CreateDataChannel",
        "ssmmessages:OpenControlChannel",
        "ssmmessages:OpenDataChannel",
        "ec2messages:AcknowledgeMessage",
        "ec2messages:DeleteMessage",
        "ec2messages:FailMessage",
        "ec2messages:GetEndpoint",
        "ec2messages:GetMessages",
        "ec2messages:SendReply"
      ]
      Resource = "*"
    }]
  })
}

# ----------------------------------------
# IAM ROLE — EC2 APP
# ----------------------------------------
resource "aws_iam_role" "ec2_app" {
  name = "ec2-app-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })

  tags = { Terraform = "true", Environment = "production" }
}

resource "aws_iam_role_policy_attachment" "ec2_app_secrets" {
  role       = aws_iam_role.ec2_app.name
  policy_arn = aws_iam_policy.secrets_read.arn
}

resource "aws_iam_role_policy_attachment" "ec2_app_logs" {
  role       = aws_iam_role.ec2_app.name
  policy_arn = aws_iam_policy.cloudwatch_logs.arn
}

resource "aws_iam_role_policy_attachment" "ec2_app_s3" {
  role       = aws_iam_role.ec2_app.name
  policy_arn = aws_iam_policy.s3_app_access.arn
}

resource "aws_iam_role_policy_attachment" "ec2_app_ssm" {
  role       = aws_iam_role.ec2_app.name
  policy_arn = aws_iam_policy.ssm_access.arn
}

# ----------------------------------------
# INSTANCE PROFILE — EC2 APP
# ----------------------------------------
resource "aws_iam_instance_profile" "ec2_app" {
  name = "ec2-app-instance-profile"
  role = aws_iam_role.ec2_app.name

  tags = { Terraform = "true", Environment = "production" }
}

# ----------------------------------------
# IAM ROLE — ECS TASK EXECUTION
# ----------------------------------------
resource "aws_iam_role" "ecs_task_execution" {
  name = "ecs-task-execution-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ecs-tasks.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })

  tags = { Terraform = "true", Environment = "production" }
}

resource "aws_iam_role_policy_attachment" "ecs_execution_managed" {
  role       = aws_iam_role.ecs_task_execution.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

resource "aws_iam_role_policy_attachment" "ecs_execution_secrets" {
  role       = aws_iam_role.ecs_task_execution.name
  policy_arn = aws_iam_policy.secrets_read.arn
}

# ----------------------------------------
# IAM ROLE — ECS TASK (app permissions)
# ----------------------------------------
resource "aws_iam_role" "ecs_task_app" {
  name = "ecs-task-app-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ecs-tasks.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })

  tags = { Terraform = "true", Environment = "production" }
}

resource "aws_iam_role_policy_attachment" "ecs_task_app_secrets" {
  role       = aws_iam_role.ecs_task_app.name
  policy_arn = aws_iam_policy.secrets_read.arn
}

resource "aws_iam_role_policy_attachment" "ecs_task_app_logs" {
  role       = aws_iam_role.ecs_task_app.name
  policy_arn = aws_iam_policy.cloudwatch_logs.arn
}

resource "aws_iam_role_policy_attachment" "ecs_task_app_s3" {
  role       = aws_iam_role.ecs_task_app.name
  policy_arn = aws_iam_policy.s3_app_access.arn
}

