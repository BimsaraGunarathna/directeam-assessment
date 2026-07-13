# Terraform Bootstrap

This directory contains everything needed to set up the **remote state backend** and the **scoped IAM role** for the main project (`../terraform/`).

All operations are performed through **assumed roles** — no IAM policies are attached directly to your IAM user.

## Files in this directory

| File | Purpose |
|------|---------|
| `bootstrap-admin-role-trust-policy.json` | Trust policy for the **bootstrap admin role** (allows your IAM user to assume it) |
| `bootstrap-admin-role-policy.json` | Permissions policy for the **bootstrap admin role** (creates roles, policies, and S3 buckets) |
| `trust-policy.json` | Trust policy for the **Terraform IAM role** (allows your account to assume it) |
| `terraform-policy.json` | Permissions policy for the **Terraform IAM role** — EKS (incl. add-ons), EC2/VPC, IAM (IRSA/node roles + service-linked roles), KMS (cluster secret encryption), SQS, EventBridge, CloudWatch Logs, and the scoped S3 state bucket |
| `main.tf` | Terraform to create the S3 state bucket only |

## Workflow overview

```
Step 0 — Your IAM user has basic IAM permissions (or you use an existing admin role)
Step 1 — Create bootstrap admin role + policy via AWS CLI
Step 2 — Assume bootstrap admin role
Step 3 — Using bootstrap admin role, create Terraform role + policy
Step 4 — Assume Terraform role
Step 5 — Run bootstrap Terraform to create the S3 bucket
Step 6 — Run ../terraform/ with S3 remote state
```

## Prerequisites (Step 0)

**Tooling:** Terraform **≥ 1.10** (required for native S3 backend state locking, `use_lockfile`), AWS CLI v2, and `jq`.

Your IAM user (or current role) needs permission to **create IAM roles and policies**. This is a one-time bootstrap requirement. In most AWS environments, you start with an admin or power-user identity that already has these permissions.

> If your current identity has **no IAM permissions at all**, you cannot self-bootstrap. You would need an administrator to create the bootstrap admin role for you.

## Step 1 — Create the bootstrap admin role

This role is what your IAM user will assume to create the Terraform role and S3 bucket.

### 1.1 Set variables

```bash
export AWS_REGION="us-east-1"
export ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
export USER_ARN=$(aws sts get-caller-identity --query Arn --output text)
```

### 1.2 Create the bootstrap admin policy

```bash
aws iam create-policy \
  --policy-name "directeam-bootstrap-admin-policy" \
  --policy-document file://bootstrap-admin-role-policy.json \
  --region "$AWS_REGION"
```

### 1.3 Create the bootstrap admin role with trust policy

Substitute your IAM user ARN into the trust policy, then create the role:

```bash
sed "s|<USER_ARN>|${USER_ARN}|g" bootstrap-admin-role-trust-policy.json > /tmp/bootstrap-admin-trust-rendered.json

aws iam create-role \
  --role-name "directeam-bootstrap-admin" \
  --assume-role-policy-document file:///tmp/bootstrap-admin-trust-rendered.json \
  --region "$AWS_REGION"
```

### 1.4 Attach the policy to the bootstrap admin role

```bash
aws iam attach-role-policy \
  --role-name "directeam-bootstrap-admin" \
  --policy-arn "arn:aws:iam::${ACCOUNT_ID}:policy/directeam-bootstrap-admin-policy" \
  --region "$AWS_REGION"
```

## Step 2 — Assume the bootstrap admin role

```bash
BOOTSTRAP_CREDS=$(aws sts assume-role \
  --role-arn "arn:aws:iam::${ACCOUNT_ID}:role/directeam-bootstrap-admin" \
  --role-session-name bootstrap-admin \
  --duration-seconds 3600 \
  --output json)

export AWS_ACCESS_KEY_ID=$(echo $BOOTSTRAP_CREDS | jq -r '.Credentials.AccessKeyId')
export AWS_SECRET_ACCESS_KEY=$(echo $BOOTSTRAP_CREDS | jq -r '.Credentials.SecretAccessKey')
export AWS_SESSION_TOKEN=$(echo $BOOTSTRAP_CREDS | jq -r '.Credentials.SessionToken')
```

Verify you assumed it correctly:

```bash
aws sts get-caller-identity
# Arn should contain: directeam-bootstrap-admin
```

## Step 3 — Create the Terraform role and policy

Now you are operating as the bootstrap admin role. Create the scoped role that Terraform will use.

### 3.1 Create the Terraform policy

```bash
export ROLE_NAME="directeam-terraform-eks"

aws iam create-policy \
  --policy-name "${ROLE_NAME}-policy" \
  --policy-document file://terraform-policy.json \
  --region "$AWS_REGION"
```

> **Note:** The policy JSON references `arn:aws:s3:::directeam-terraform-state-*` which matches the bucket this bootstrap will create. If you change the bucket naming convention in `main.tf`, update the S3 resource ARNs in `terraform-policy.json` first.

### 3.2 Create the Terraform role with trust policy

```bash
sed "s/<ACCOUNT_ID>/${ACCOUNT_ID}/g" trust-policy.json > /tmp/trust-policy-rendered.json

aws iam create-role \
  --role-name "$ROLE_NAME" \
  --assume-role-policy-document file:///tmp/trust-policy-rendered.json \
  --region "$AWS_REGION"
```

### 3.3 Attach the policy to the Terraform role

```bash
aws iam attach-role-policy \
  --role-name "$ROLE_NAME" \
  --policy-arn "arn:aws:iam::${ACCOUNT_ID}:policy/${ROLE_NAME}-policy" \
  --region "$AWS_REGION"
```

## Step 4 — Assume the Terraform role

Drop the bootstrap admin credentials and assume the Terraform role:

```bash
unset AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN

TF_CREDS=$(aws sts assume-role \
  --role-arn "arn:aws:iam::${ACCOUNT_ID}:role/${ROLE_NAME}" \
  --role-session-name terraform-local \
  --duration-seconds 3600 \
  --output json)

export AWS_ACCESS_KEY_ID=$(echo $TF_CREDS | jq -r '.Credentials.AccessKeyId')
export AWS_SECRET_ACCESS_KEY=$(echo $TF_CREDS | jq -r '.Credentials.SecretAccessKey')
export AWS_SESSION_TOKEN=$(echo $TF_CREDS | jq -r '.Credentials.SessionToken')
```

Verify:

```bash
aws sts get-caller-identity
# Arn should contain: directeam-terraform-eks
```

## Step 5 — Create the S3 state bucket (Terraform)

With the Terraform role active, run the bootstrap Terraform. This only creates the S3 bucket for remote state.

```bash
cd bootstrap/
terraform init
terraform apply
```

Copy the `state_bucket` and `backend_config_command` outputs.

## Step 6 — Initialize the main project with the S3 backend

The `../terraform/versions.tf` already declares `backend "s3" {}`. Pass the backend settings on init:

```bash
cd ../terraform/
terraform init \
  -backend-config="bucket=directeam-terraform-state-ACCOUNT_ID" \
  -backend-config="key=terraform.tfstate" \
  -backend-config="region=us-east-1" \
  -backend-config="encrypt=true" \
  -backend-config="use_lockfile=true"
```

> Replace `ACCOUNT_ID` with your actual AWS account ID, or copy-paste the exact command from the bootstrap output `backend_config_command`.

## Step 7 — Run the main project

```bash
terraform apply
```

## Step 8 — Deploy Kubernetes manifests

```bash
cd ../k8s/
bash apply.sh
```

## Validation

To verify you are using the Terraform role:

```bash
aws sts get-caller-identity
```

The `Arn` field should contain `directeam-terraform-eks`.

To verify state is in S3:

```bash
aws s3 ls s3://directeam-terraform-state-ACCOUNT_ID/
```

You should see `terraform.tfstate` and `.terraform.tfstate.lock.info` (when a lock is active).

## Cleanup

Destroy the main infrastructure **first**, then the S3 bucket:

```bash
cd terraform/
terraform destroy

cd ../bootstrap/
terraform destroy
```

> **Warning:** Only destroy the bootstrap bucket **after** the main infrastructure is fully destroyed. The bucket may still contain objects that block deletion.

To remove the IAM roles and policies:

```bash
# Remove Terraform role and policy
aws iam detach-role-policy \
  --role-name directeam-terraform-eks \
  --policy-arn "arn:aws:iam::ACCOUNT_ID:policy/directeam-terraform-eks-policy"

aws iam delete-role --role-name directeam-terraform-eks
aws iam delete-policy --policy-arn "arn:aws:iam::ACCOUNT_ID:policy/directeam-terraform-eks-policy"

# Remove bootstrap admin role and policy
aws iam detach-role-policy \
  --role-name directeam-bootstrap-admin \
  --policy-arn "arn:aws:iam::ACCOUNT_ID:policy/directeam-bootstrap-admin-policy"

aws iam delete-role --role-name directeam-bootstrap-admin
aws iam delete-policy --policy-arn "arn:aws:iam::ACCOUNT_ID:policy/directeam-bootstrap-admin-policy"
```
