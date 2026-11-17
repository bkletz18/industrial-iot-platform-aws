# GitHub's immutable OIDC subject includes the owner and repo IDs, so a repo
# deleted and recreated under the same name (by anyone) cannot assume the role.
# Look it up with: gh api repos/<owner>/<repo>/actions/oidc/customization/sub
variable "github_oidc_subject" {
  description = "Repo part of the GitHub OIDC sub claim: repo:<owner>@<owner_id>/<repo>@<repo_id>"
  type        = string
  default     = "repo:bkletz18@112676159/industrial-iot-platform-aws@1460824561"
}

# Tells AWS to trust tokens issued by GitHub Actions
resource "aws_iam_openid_connect_provider" "github" {
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
}

# WHO: only GitHub Actions jobs from this one repo
data "aws_iam_policy_document" "github_assume" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringLike"
      variable = "token.actions.githubusercontent.com:sub"
      values   = ["${var.github_oidc_subject}:*"]
    }
  }
}

resource "aws_iam_role" "github_plan" {
  name               = "iot-platform-github-plan"
  assume_role_policy = data.aws_iam_policy_document.github_assume.json
}

# Plan needs to READ everything, but change nothing
resource "aws_iam_role_policy_attachment" "github_plan_readonly" {
  role       = aws_iam_role.github_plan.name
  policy_arn = "arn:aws:iam::aws:policy/ReadOnlyAccess"
}

# Plus read/write on the state bucket, for the state file and lock file
data "aws_iam_policy_document" "github_plan_state" {
  statement {
    sid       = "StateBucketList"
    actions   = ["s3:ListBucket"]
    resources = [aws_s3_bucket.tfstate.arn]
  }

  statement {
    sid       = "StateObjects"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = ["${aws_s3_bucket.tfstate.arn}/*"]
  }
}

resource "aws_iam_role_policy" "github_plan_state" {
  name   = "terraform-state"
  role   = aws_iam_role.github_plan.id
  policy = data.aws_iam_policy_document.github_plan_state.json
}

output "github_plan_role_arn" {
  value = aws_iam_role.github_plan.arn
}
