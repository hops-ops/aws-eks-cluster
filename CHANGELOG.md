### What's changed in v0.10.1

* fix: retain Karpenter resources during CoreDNS rollout (#29) (by @patrickleet)

  Retain existing CoreDNS and Karpenter resources while their features are enabled and prerequisite observations transition. Preserve initial bootstrap checks and document the EKS add-on migration and rollback.

  [[tasks/eks-coredns-karpenter-gitops]]


See full diff: [v0.10.0...v0.10.1](https://github.com/hops-ops/aws-eks-cluster/compare/v0.10.0...v0.10.1)
