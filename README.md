# EKS + Karpenter + Nginx (Blue/Red) on AWS

Production-shaped Infrastructure-as-Code that provisions an AWS **EKS** cluster,
uses **Karpenter** to autoscale compute, and serves two Nginx pages behind an
**AWS Application Load Balancer (ALB)**:

- `http://<ALB_DNS>/blue` → `blue.html`
- `http://<ALB_DNS>/red`  → `red.html`

All resources are pinned to **us-east-1**, and every EC2 instance (bootstrap and
Karpenter-provisioned) enforces **IMDSv2** (`httpTokens: required`) per the org
restrictions.

---

## ⚠️ Deployment blocker (read first)

The AWS credentials available in this environment **cannot deploy this stack**.
Probed on 2026-07-13:

| Identity | EC2 / ELBv2 | EKS | IAM (create roles) |
|---|---|---|---|
| `user/bimsara.gunarathna` | ❌ denied | ❌ denied | ❌ denied |
| `role/aws-ha-web-stack-deployer` (assumed) | ✅ allowed | ❌ `AccessDenied` on `eks:*` | ❌ `AccessDenied` on `iam:*` |

The only assumable role (`aws-ha-web-stack-deployer`) is scoped for an EC2/ALB
"HA web stack" — it has **no EKS permissions and no IAM role-creation
permissions**, both of which are mandatory here (EKS control plane + IRSA / node
/ Karpenter roles). `terraform apply` was intentionally **not** run to avoid
leaving orphaned VPC resources after a mid-apply failure.

**To deploy:** supply credentials (or an assumable role) that include at minimum
`eks:*`, `iam:*` (CreateRole/PassRole/AttachRolePolicy/CreatePolicy),
`ec2:*`, `elasticloadbalancing:*`, `sqs:*`, `ssm:GetParameter*`, and
`kms:*`. Then follow **Deploy** below — the code is `terraform validate`-clean
and the plan resolves to 33 resources.

---

## Architecture

```
                       Internet
                          │
                   ┌──────▼──────┐   managed by
                   │  AWS ALB    │◄──AWS Load Balancer Controller (IRSA)
                   │ /blue /red  │
                   └──────┬──────┘
                          │ target-type: ip
              ┌───────────▼───────────┐
              │   Nginx Deployment    │  6 replicas, nodeSelector role=app
              │  blue.html / red.html │  (ConfigMaps)
              └───────────┬───────────┘
                          │ schedules on
        ┌─────────────────▼──────────────────┐
        │  Karpenter-provisioned EC2 nodes    │  IMDSv2 required
        │  (NodePool + EC2NodeClass)          │
        └─────────────────┬───────────────────┘
                          │ controller runs on
        ┌─────────────────▼──────────────────┐
        │  Bootstrap Managed Node Group       │  2× t3.medium, IMDSv2
        │  (Karpenter, CoreDNS, ALB ctrl)     │
        └─────────────────┬───────────────────┘
                   ┌───────▼────────┐
                   │  EKS Control   │  v1.31
                   │  Plane         │
                   └───────┬────────┘
                   ┌───────▼────────┐
                   │  VPC (3 AZ)    │  public + private subnets, 1 NAT
                   │  tagged for    │  karpenter.sh/discovery,
                   │  discovery     │  kubernetes.io/role/elb
                   └────────────────┘
```

---

## Repository layout

```
directeam/
├── terraform/                 # Phase 1: infrastructure + controllers
│   ├── versions.tf            # provider & TF version pins
│   ├── variables.tf           # region (us-east-1 enforced), names, CIDR
│   ├── terraform.tfvars       # centralized values (region = us-east-1)
│   ├── providers.tf           # aws + kubernetes + helm (token auth)
│   ├── main.tf                # root composition — wires the modules together
│   ├── outputs.tf
│   └── modules/               # reusable local modules
│       ├── network/           #   VPC, subnets, discovery/ELB tags
│       ├── eks-cluster/       #   control plane + bootstrap node group (IMDSv2)
│       ├── karpenter/         #   Karpenter IAM/queue + Helm release
│       └── alb-controller/    #   ALB controller IRSA + Helm release
└── k8s/                       # Phases 2-4: cluster-side config
    ├── karpenter-nodeclass.yaml   # EC2NodeClass (httpTokens: required)
    ├── karpenter-nodepool.yaml    # NodePool (labels nodes role=app)
    ├── nginx-configmap.yaml       # blue.html, red.html, nginx routing conf
    ├── nginx-deployment.yaml      # namespace + HA Deployment
    ├── nginx-service.yaml         # ClusterIP service
    ├── nginx-ingress.yaml         # ALB Ingress: /blue /red /
    └── apply.sh                   # renders + applies all manifests
```

---

## Prerequisites

- Terraform ≥ 1.10 (native S3 backend locking), `kubectl`, `helm`, `aws` CLI,
  and `envsubst` (from `gettext`) on `PATH`.
- AWS credentials with the permissions listed in the blocker section above,
  in **us-east-1**.

---

## Deploy

```bash
# 1. Provision infra + install Karpenter and the ALB controller
cd terraform
terraform init
terraform apply            # ~15-20 min (EKS control plane is the long pole)

# 2. Apply Karpenter NodePool/EC2NodeClass + the Nginx app + Ingress
cd ../k8s
./apply.sh                 # renders node-role/cluster-name from TF outputs,
                           # updates kubeconfig, applies manifests, prints ALB DNS
```

`apply.sh` injects the Karpenter node IAM role name and cluster name (from
`terraform output`) into the EC2NodeClass via `envsubst`, then waits for the ALB
DNS name to be published on the Ingress.

---

## How the acceptance criteria are met

| Criterion | Where | Notes |
|---|---|---|
| **1. Clean IaC, proper discovery tagging** | `terraform/` | Reusable local modules composed from `main.tf`; private subnets + node SG tagged `karpenter.sh/discovery=<cluster>`; public subnets tagged `kubernetes.io/role/elb=1`; `terraform validate`/`fmt` clean. |
| **VPC network** | `modules/network` | 3-AZ VPC, public/private subnets, single NAT. |
| **EKS control plane** | `modules/eks-cluster` | Managed control plane v1.31, public endpoint, creator admin access entry. |
| **Karpenter Controller IAM (Create/Delete EC2 + PassRole)** | `modules/karpenter` | `karpenter` submodule with `enable_v1_permissions`; Pod Identity association. |
| **ALB Controller IAM** | `modules/alb-controller` | IRSA role via `iam-role-for-service-accounts-eks` + `attach_load_balancer_controller_policy`. |
| **Bootstrap node group (2× t3.medium)** | `modules/eks-cluster` | `eks_managed_node_groups.bootstrap`, min/desired 2, hosts controllers + CoreDNS. |
| **2. Karpenter provisions new nodes** | `k8s/karpenter-*.yaml` | NodePool labels nodes `role=app`; Nginx `nodeSelector: role=app` guarantees pods can only run on Karpenter nodes → forces provisioning. |
| **EC2NodeClass** | `karpenter-nodeclass.yaml` | AL2023 latest, subnet/SG discovery, **`metadataOptions.httpTokens: required`** (IMDSv2). |
| **Nginx ConfigMaps (blue/red)** | `nginx-configmap.yaml` | `blue.html`, `red.html`, plus routing `default.conf`. |
| **HA Nginx Deployment w/ mounted configmap** | `nginx-deployment.yaml` | 6 replicas, topology spread, readiness/liveness probes, ConfigMap volume mounts. |
| **3. `/blue` → blue, `/red` → red** | `nginx-configmap.yaml` + `nginx-ingress.yaml` | ALB Ingress forwards `/blue`,`/red`,`/` to the service; Nginx `try_files` serves the matching HTML. |
| **Region us-east-1 only** | `variables.tf` + `terraform.tfvars` | Single `region` variable (default `us-east-1`) feeds the one `aws` provider, so **every** resource inherits it; a `validation` block rejects any other value before any API call. |
| **Reusable modules** | `modules/*` | Each module has clean `variables.tf`/`outputs.tf` and wraps one concern (network / cluster / karpenter / alb); the root only wires inputs→outputs, so modules can be reused across environments. |
| **IMDSv2 required** | `eks.tf` + `karpenter-nodeclass.yaml` | `httpTokens: required` on both bootstrap and Karpenter nodes. |

---

## Verification

```bash
# Karpenter is provisioning nodes (criterion 2)
kubectl get nodes -L role,karpenter.sh/nodepool,node.kubernetes.io/instance-type
kubectl get nodeclaims                       # Karpenter NodeClaims
kubectl -n kube-system logs -l app.kubernetes.io/name=karpenter -f

# App is up and Ingress has an ALB
kubectl -n nginx get pods -o wide            # spread across role=app nodes
kubectl -n nginx get ingress nginx

# Functional check (criterion 3)
ALB=$(kubectl -n nginx get ingress nginx -o jsonpath='{.status.loadBalancer.ingress[0].hostname}')
curl -s http://$ALB/blue | grep -i blue
curl -s http://$ALB/red  | grep -i red
```

Every Karpenter node enforces IMDSv2:

```bash
NODE_ID=$(kubectl get nodes -l role=app -o jsonpath='{.items[0].spec.providerID}' | sed 's|.*/||')
aws ec2 describe-instances --instance-ids "$NODE_ID" \
  --query 'Reservations[].Instances[].MetadataOptions.HttpTokens' --region us-east-1
# -> "required"
```

---

## Teardown

```bash
# Remove app + Ingress first so the ALB controller deletes the ALB,
# then let Karpenter drain its nodes before destroying infra.
kubectl delete -f k8s/nginx-ingress.yaml -f k8s/nginx-service.yaml \
  -f k8s/nginx-configmap.yaml -f k8s/nginx-deployment.yaml
kubectl delete -f k8s/karpenter-nodepool.yaml   # deprovisions Karpenter nodes
cd terraform && terraform destroy
```

---

## Cost-optimized defaults

Variable defaults are set to the least-costly workable option; override any of
them in `terraform.tfvars` for production hardening.

| Variable | Default | Why cheapest | Production override |
|---|---|---|---|
| `single_nat_gateway` | `true` | One NAT gateway instead of one per AZ (~$32/mo each saved) | `false` for per-AZ HA |
| `bootstrap_capacity_type` | `SPOT` | ~70% cheaper than on-demand; the managed ASG self-heals reclaims | `ON_DEMAND` for controller stability |
| `bootstrap_instance_types` | `["t3.medium"]` | Smallest type that satisfies the brief and hosts the controllers | larger/multiple types |
| `bootstrap_min/desired_size` | `2` | Minimum required for HA control-plane add-ons | raise for headroom |
| Karpenter NodePool capacity | `spot` first | Karpenter picks the cheapest offering, falling back to on-demand | pin `on-demand` |

The EKS control plane (~$0.10/hr) and Karpenter-provisioned application nodes
scale to zero-ish are the only unavoidable spend; nothing runs larger than it
must by default.

## Design decisions

- **`terraform-aws-modules`** (vpc / eks / eks-karpenter / iam) — the de-facto
  production standard; keeps IRSA, the interruption SQS queue, node roles and
  access entries correct without hand-rolling IAM.
- **Pod Identity for Karpenter, IRSA for the ALB controller** — Pod Identity is
  the newer/simpler path (used where the module supports it cleanly); the ALB
  controller uses the well-trodden IRSA module with its bundled policy.
- **`nodeSelector: role=app`** on Nginx — makes the Karpenter demonstration
  deterministic: app pods *cannot* fit on the bootstrap group, so Karpenter
  must launch nodes (visible as pending pods → new NodeClaims).
- **Nginx does the path routing** — the brief calls for "internal Nginx
  routing", so a single Deployment serves both paths via `try_files`; the ALB
  Ingress simply forwards `/blue` and `/red` to that service.
- **Single NAT gateway** — cost trade-off appropriate for an exam; switch
  `single_nat_gateway = false` in `vpc.tf` for full per-AZ HA.
```
