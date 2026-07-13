# Architecture — EKS + Karpenter + Nginx (Blue/Red)

This document describes the **complete current setup** end to end: the
state/IAM bootstrap layer, the modular Terraform infrastructure layer, and the
Kubernetes application layer. It is the single source of truth for how the
pieces fit together, in what order they are provisioned, and which constraints
apply.

---

## 1. System overview

The stack provisions a production-shaped AWS EKS cluster whose compute is
autoscaled by **Karpenter**, and exposes an Nginx app through an **AWS
Application Load Balancer (ALB)** with path routing:

- `http://<ALB_DNS>/blue` → `blue.html`
- `http://<ALB_DNS>/red`  → `red.html`

Everything runs in **us-east-1**, and every EC2 instance enforces **IMDSv2**
(`httpTokens: required`), per org restrictions.

Three layers, provisioned in order:

```
┌───────────────────────────────────────────────────────────────────────┐
│ Layer 0 — bootstrap/   Remote state + scoped Terraform IAM role         │
│                        (S3 state bucket, IAM role/policies via CLI)     │
├───────────────────────────────────────────────────────────────────────┤
│ Layer 1 — terraform/   VPC → EKS → Karpenter IAM → ALB IRSA             │
│                        (reusable local modules, S3 remote state)        │
├───────────────────────────────────────────────────────────────────────┤
│ Layer 2 — k8s/         Karpenter NodePool/NodeClass, Nginx, ALB Ingress │
│                        (kubectl-applied manifests)                      │
└───────────────────────────────────────────────────────────────────────┘
```

---

## 2. High-level runtime architecture

```
                                  Internet
                                     │  HTTP :80  /blue  /red
                              ┌──────▼───────┐
                              │   AWS ALB    │  internet-facing
                              │ (Ingress)    │◄── managed by AWS Load Balancer
                              └──────┬───────┘        Controller (IRSA)
                                     │ target-type: ip → pod IPs
                          ┌──────────▼───────────┐
                          │  Nginx Deployment    │  6 replicas
                          │  Service (ClusterIP) │  nodeSelector role=app
                          │  blue.html / red.html│  (ConfigMap volumes)
                          └──────────┬───────────┘
                                     │ pods pending → triggers
                     ┌───────────────▼────────────────┐
                     │  Karpenter                      │
                     │  NodePool (what) +              │  provisions EC2
                     │  EC2NodeClass (how, IMDSv2)     │  on demand (spot-first)
                     └───────────────┬────────────────┘
                                     │ runs application pods on
        ┌────────────────────────────▼─────────────────────────────┐
        │  Karpenter-provisioned nodes    │   Bootstrap MNG          │
        │  label role=app                 │   2× t3.medium (SPOT)    │
        │  spot-first, c/m/r >gen2         │   label role=bootstrap   │
        │  IMDSv2 required                 │   hosts controllers:     │
        │                                  │   Karpenter, CoreDNS,    │
        │                                  │   ALB controller, kube-* │
        └────────────────────────────┬─────┴──────────────┬──────────┘
                                     │ join                │
                              ┌───────▼─────────────────────▼──────┐
                              │  EKS Control Plane (v1.31)          │
                              │  public endpoint, Pod Identity +    │
                              │  IRSA (OIDC), access entries        │
                              └──────────────┬──────────────────────┘
                                             │
        ┌────────────────────────────────────▼─────────────────────────────┐
        │  VPC 10.0.0.0/16 — 3 AZs (us-east-1a/b/c)                          │
        │  public subnets   → tag kubernetes.io/role/elb=1  (ALB)           │
        │  private subnets  → tag karpenter.sh/discovery=<cluster>          │
        │                     tag kubernetes.io/role/internal-elb=1         │
        │  single NAT gateway (cost) · IGW · route tables                   │
        └───────────────────────────────────────────────────────────────────┘

        Side channel: SQS interruption queue + EventBridge rules feed
        Karpenter spot-interruption / rebalance / health events.
```

---

## 3. Directory layout

```
directeam/
├── ARCHITECTURE.md              # this document
├── README.md                    # deploy guide + acceptance-criteria mapping
├── .gitignore
│
├── bootstrap/                   # Layer 0 — state backend + scoped IAM role
│   ├── main.tf                  #   S3 state bucket (versioned, encrypted, private)
│   ├── variables.tf             #   region
│   ├── outputs.tf               #   bucket name + backend init command + next steps
│   ├── providers.tf             #   terraform{} + aws provider pin
│   ├── trust-policy.json        #   who may assume the Terraform role
│   ├── terraform-policy.json    #   what the Terraform role may do
│   ├── admin-user-policy.json   #   one-time admin policy to create role + bucket
│   └── README.md                #   step-by-step bootstrap runbook
│
├── terraform/                   # Layer 1 — infrastructure (reusable modules)
│   ├── versions.tf              #   TF/provider pins + backend "s3" {}
│   ├── providers.tf             #   aws + kubernetes + helm (token auth), data sources
│   ├── variables.tf             #   region (us-east-1 enforced), names, CIDR, cost flags
│   ├── terraform.tfvars         #   centralized values (region = us-east-1)
│   ├── main.tf                  #   root composition — wires modules together
│   ├── outputs.tf               #   cluster name/endpoint, kubectl cmd, node role
│   └── modules/
│       ├── network/             #   VPC, subnets, discovery/ELB tags
│       ├── eks-cluster/         #   control plane + bootstrap node group (IMDSv2)
│       ├── karpenter/           #   Karpenter IAM + SQS queue + Helm release
│       └── alb-controller/      #   ALB controller IRSA + Helm release
│
└── k8s/                         # Layer 2 — cluster-side manifests
    ├── karpenter-nodeclass.yaml #   EC2NodeClass (httpTokens: required)
    ├── karpenter-nodepool.yaml  #   NodePool (labels nodes role=app)
    ├── nginx-configmap.yaml     #   blue.html, red.html, routing conf
    ├── nginx-deployment.yaml    #   namespace + HA Deployment
    ├── nginx-service.yaml       #   ClusterIP service
    ├── nginx-ingress.yaml       #   ALB Ingress: /blue /red /
    └── apply.sh                 #   renders + applies all manifests
```

---

## 4. Layer 0 — `bootstrap/` (remote state + scoped IAM)

Purpose: create the Terraform **remote state backend** and a **least-privilege
IAM role** that the main project assumes. Run once, before `terraform/`.

### 4.1 Remote state (`main.tf`)

- **S3 bucket** `directeam-terraform-state-<ACCOUNT_ID>` with:
  - **Versioning enabled** — state history / rollback.
  - **SSE (AES256)** — encryption at rest.
  - **Public access block** (all four flags) — bucket is fully private.
- **Native S3 locking** (Terraform ≥ 1.10, `use_lockfile=true`) — no DynamoDB
  table needed; the lock is an object alongside the state.

The main project (`terraform/versions.tf`) declares `backend "s3" {}` and is
initialized with the backend settings emitted by the bootstrap
`backend_config_command` output.

### 4.2 Scoped IAM (JSON policies, applied via AWS CLI)

| File | Role in the flow |
|---|---|
| `admin-user-policy.json` | One-time policy for the **initial admin** identity so it can create the Terraform role, its policy, and the state bucket. |
| `trust-policy.json` | Trust policy — **who may assume** the Terraform role (account root; `<ACCOUNT_ID>` substituted at create time). |
| `terraform-policy.json` | Permissions policy — **what Terraform may do** (EKS incl. add-ons, EC2/VPC, IAM for IRSA/node + service-linked roles, KMS for cluster secret encryption, SQS, EventBridge, CloudWatch Logs, the scoped S3 state bucket). The ALB itself is created at runtime by the ALB controller's IRSA role, not this policy. |

Provisioning identity flow:

```
initial admin identity ──creates──► IAM role  directeam-terraform-eks
       (admin-user-policy)          │  trust:  account root (trust-policy)
                                     │  perms:  terraform-policy
                                     ▼
        assume-role ───────────► scoped Terraform session
                                     │
                                     ▼
                 runs bootstrap S3 bucket + main terraform/
```

> Note: this scoped role is the identity the project is *designed* to run as.
> In the current environment the only assumable role
> (`aws-ha-web-stack-deployer`) lacks EKS/IAM permissions, so `terraform apply`
> requires either creating `directeam-terraform-eks` per the bootstrap runbook
> or supplying equivalently-privileged credentials. See README → "Deployment
> blocker".

---

## 5. Layer 1 — `terraform/` (infrastructure)

Root `main.tf` composes four **reusable local modules**; each module wraps one
concern with clean `variables.tf`/`outputs.tf`, and the root only maps one
module's outputs into the next's inputs.

```
        var.region = us-east-1 ─┐  (single aws provider ⇒ every resource inherits it)
                                ▼
  data.aws_availability_zones ─► local.azs (first 3)
                                │
   module.network ─────────────┤ vpc_id, private_subnets, public_subnets
        │ VPC, subnets, tags    │
        ▼                       │
   module.eks_cluster ──────────┤ cluster_name, endpoint, oidc_provider_arn, CA
        │ control plane +       │
        │ bootstrap MNG (IMDSv2)│
        ├───────────────────────┤
        ▼                       ▼
   module.karpenter        module.alb_controller
   IAM+SQS+Helm            IRSA+Helm
        │                       │
        ▼                       ▼
   node_iam_role_name      irsa_role_arn
   (→ used by EC2NodeClass in Layer 2)
```

### 5.1 Providers & auth (`providers.tf`)

- One **`aws`** provider, `region = var.region`, with `default_tags`.
- **`kubernetes`** and **`helm`** providers authenticate to the freshly-created
  cluster with a **short-lived token** (`data.aws_eks_cluster_auth`) derived
  from the module's endpoint + CA — no static kubeconfig is written.

### 5.2 Modules

| Module | Wraps | Key responsibilities |
|---|---|---|
| `network` | `terraform-aws-modules/vpc ~> 5.13` | 3-AZ VPC (`10.0.0.0/16`), public+private subnets, single NAT, discovery/ELB subnet tags. |
| `eks-cluster` | `terraform-aws-modules/eks ~> 20.34` | Control plane v1.31, public endpoint, creator admin access entry, core add-ons (coredns, vpc-cni, kube-proxy, pod-identity-agent), **bootstrap MNG** (2× t3.medium, SPOT, IMDSv2), node-SG discovery tag. |
| `karpenter` | `eks//modules/karpenter ~> 20.34` + `helm_release` | Controller IAM (v1 permission set: Create/Delete EC2 + PassRole), **Pod Identity** association, node IAM role + instance profile, **SQS interruption queue** + EventBridge rules, access entry; installs Karpenter chart `1.1.1` onto the bootstrap group. |
| `alb-controller` | `iam-role-for-service-accounts-eks ~> 5.52` + `helm_release` | **IRSA** role with the bundled LB-controller policy; installs `aws-load-balancer-controller` chart `1.10.1`. |

### 5.3 State

Remote state in the bootstrap S3 bucket with native locking; encrypted;
versioned. Configured via `backend "s3" {}` + `-backend-config` on `init`.

---

## 6. Layer 2 — `k8s/` (Karpenter config + Nginx app)

Applied by `apply.sh`, which pulls `cluster_name` and
`karpenter_node_iam_role_name` from `terraform output`, renders them into the
EC2NodeClass with `envsubst`, updates kubeconfig, applies everything, and waits
for the ALB DNS name.

### 6.1 Karpenter provisioning

- **`EC2NodeClass` (default)** — *how* nodes launch: AL2023 latest AMI; subnet
  and security-group **discovery via `karpenter.sh/discovery=<cluster>`**;
  **`metadataOptions.httpTokens: required`** (IMDSv2); uses the node IAM role
  from Layer 1.
- **`NodePool` (default)** — *what/when*: linux/amd64, **capacity-type
  `spot` then `on-demand`** (cheapest first), instance categories `c/m/r`
  generation > 2, `role=app` node label, CPU limit 100, consolidation
  `WhenEmptyOrUnderutilized`.

### 6.2 Nginx application

- **Namespace** `nginx`.
- **ConfigMaps** — `nginx-content` (`blue.html`, `red.html`) and `nginx-conf`
  (`default.conf` implementing the routing).
- **Deployment** — 6 replicas, **`nodeSelector: role=app`** (so pods can only
  land on Karpenter nodes → forces provisioning, a deterministic autoscaling
  demo), topology spread across hosts, readiness/liveness on `/`, ConfigMap
  volume mounts (`/usr/share/nginx/html`, `/etc/nginx/conf.d`).
- **Service** — `ClusterIP` on port 80.
- **Ingress** — `ingressClassName: alb`, `scheme: internet-facing`,
  `target-type: ip`, health check `/`; forwards `/blue`, `/red`, `/` to the
  service. Nginx does the path→file routing via `try_files`.

### 6.3 Request path

```
client ──/blue──► ALB listener :80 ──rule /blue──► target group (pod IPs)
                                                        │
                                              nginx: location /blue
                                              try_files /blue.html ──► blue.html
```

---

## 7. Provisioning & teardown order

```
Provision                             Teardown (reverse)
─────────                             ──────────────────
0. bootstrap: IAM role + S3 bucket    6. kubectl delete nginx + nodepool
1. terraform init (S3 backend)        5. terraform destroy (terraform/)
2. terraform apply (VPC→EKS→          4. terraform destroy (bootstrap/)
   Karpenter→ALB controller)          3. delete IAM role/policy (optional)
3. k8s: NodePool + EC2NodeClass
4. k8s: Nginx Deployment/Svc/Ingress
5. ALB provisions; Karpenter scales
```

Delete the app/Ingress **before** destroying infra so the ALB controller
removes the ALB, and delete the NodePool so Karpenter drains its nodes; then
destroy `terraform/`, then the bootstrap bucket.

---

## 8. Security & constraints

| Concern | Mechanism |
|---|---|
| **Region lock (us-east-1)** | Single `region` var (default `us-east-1`) feeds the one `aws` provider ⇒ all resources inherit it; a `validation` block rejects any other value before any API call. |
| **IMDSv2 required** | `httpTokens: required` on the bootstrap MNG (`eks-cluster`) *and* on Karpenter nodes (`EC2NodeClass`). |
| **Least-privilege provisioning** | Scoped `directeam-terraform-eks` IAM role (bootstrap `terraform-policy.json`) assumed for all applies. |
| **Workload identity** | Karpenter via **Pod Identity**; ALB controller via **IRSA/OIDC** — no static AWS keys in-cluster. |
| **State protection** | S3 state bucket is private (public-access-block), encrypted (SSE-AES256), versioned, with native lockfile. |
| **Network** | Nodes in private subnets; only the ALB is internet-facing; egress via NAT. |

---

## 9. Cost-optimized defaults

| Variable | Default | Why cheapest | Production override |
|---|---|---|---|
| `single_nat_gateway` | `true` | One NAT vs one-per-AZ (~$32/mo each saved) | `false` for per-AZ HA |
| `bootstrap_capacity_type` | `SPOT` | ~70% cheaper; managed ASG self-heals reclaims | `ON_DEMAND` for controller stability |
| `bootstrap_instance_types` | `["t3.medium"]` | Smallest type satisfying the brief | larger/multiple |
| `bootstrap_min/desired_size` | `2` | Minimum for HA add-ons | raise for headroom |
| Karpenter NodePool capacity | `spot` first | Karpenter picks cheapest, on-demand fallback | pin `on-demand` |

Unavoidable spend: the EKS control plane (~$0.10/hr) and whatever application
nodes Karpenter must run; nothing is oversized by default.

---

## 10. Component & version reference

| Component | Version / pin |
|---|---|
| Terraform | `>= 1.10` (native S3 backend state locking) |
| AWS provider | `~> 5.80` |
| Kubernetes provider | `~> 2.35` |
| Helm provider | `~> 2.17` |
| VPC module | `~> 5.13` |
| EKS module (+ karpenter submodule) | `~> 20.34` |
| IRSA module | `~> 5.52` |
| EKS / Kubernetes | `1.31` |
| Karpenter chart | `1.1.1` |
| AWS Load Balancer Controller chart | `1.10.1` |
| Nginx image | `nginx:1.27-alpine` |

---

## 11. Acceptance-criteria traceability

| Criterion | Realized by |
|---|---|
| Clean IaC + discovery tagging | `terraform/` reusable modules; subnet/SG `karpenter.sh/discovery` + `kubernetes.io/role/elb` tags |
| VPC / EKS / IAM (Karpenter + ALB) / bootstrap MNG | `modules/network`, `modules/eks-cluster`, `modules/karpenter`, `modules/alb-controller` |
| Karpenter provisions nodes | `role=app` NodePool label + Nginx `nodeSelector` forces provisioning |
| EC2NodeClass + NodePool | `k8s/karpenter-nodeclass.yaml`, `k8s/karpenter-nodepool.yaml` |
| Nginx ConfigMaps + HA Deployment | `k8s/nginx-configmap.yaml`, `k8s/nginx-deployment.yaml` |
| `/blue` → blue, `/red` → red via ALB | `k8s/nginx-ingress.yaml` + nginx `try_files` |
| us-east-1 only · IMDSv2 required | `variables.tf` validation · `httpTokens: required` (both node types) |
