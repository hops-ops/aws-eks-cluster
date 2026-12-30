# aws-eks-cluster

`EKSCluster` creates a standard Amazon EKS cluster for Hops workloads. It uses
Fargate only as bootstrap capacity for Karpenter and CoreDNS, then installs
Karpenter to provision EC2 nodes through `EC2NodeClass` and `NodePool` objects.

## What It Creates

- EKS cluster with API authentication mode.
- IAM roles for the control plane, Karpenter nodes, and Fargate pod execution.
- Optional KMS key for Kubernetes secrets encryption.
- IAM OIDC provider plus child `IRSA` XRs for Karpenter and the EBS CSI add-on.
- Fargate profile for the Karpenter namespace and CoreDNS pods.
- Core EKS add-ons: VPC CNI, CoreDNS, kube-proxy, EKS Pod Identity Agent, and EBS CSI.
- SQS/EventBridge interruption queue wiring for Karpenter.
- Karpenter Helm release, default `EC2NodeClass`, optional storage-NVMe `EC2NodeClass`, and default `NodePool`.
- Child Kubernetes and Helm `ProviderConfig` objects backed by the cluster kubeconfig.
- Default `hops-default` `StorageClass` using the EBS CSI provisioner.

## Minimal

```yaml
apiVersion: aws.hops.ops.com.ai/v1alpha1
kind: EKSCluster
metadata:
  name: minimal
  namespace: default
spec:
  clusterName: minimal
  region: us-east-2
  accountId: "123456789012"
  version: "1.35"
  ipFamily: ipv6
  subnetIds:
  - subnet-0000000000000000a
  - subnet-0000000000000000b
```

For IPv6 clusters, the VPC must have both IPv4 and IPv6 CIDRs. Each node
subnet must have an IPv6 CIDR and automatically assign IPv6 addresses, and the
cluster must use VPC CNI version 1.10.1 or newer.

## Standard

```yaml
apiVersion: aws.hops.ops.com.ai/v1alpha1
kind: EKSCluster
metadata:
  name: standard
  namespace: default
spec:
  clusterName: standard
  region: us-east-2
  accountId: "123456789012"
  version: "1.35"
  subnetIds:
  - subnet-0000000000000000a
  - subnet-0000000000000000b
  adminRoleArn: arn:aws:iam::123456789012:role/Admin
  tags:
    Environment: test
  karpenter:
    nodeClasses:
      storageNvme:
        enabled: true
        instanceStorePolicy: RAID0
        amiSelectorTerms:
        - alias: al2023@latest
    nodePools:
      default:
        limits:
          cpu: "4"
```

Both `karpenter.nodeClasses.default.kubelet` and
`karpenter.nodeClasses.storageNvme.kubelet` accept native EC2NodeClass kubelet
settings, for example `kubelet: {maxPods: 110}` for a cluster whose CNI supports
that density. Omit the field to retain Karpenter's defaults. Set pod limits here
for Karpenter's scheduler. With `amiFamily: Custom`, also set matching kubelet
values in `userData`: Karpenter does not bootstrap those settings for that family.
Raising the pod count does not add CPU or
memory, and applying a changed NodeClass can trigger worker replacement.

## Move CoreDNS to Karpenter EC2 nodes

Use this rollout on a running cluster with healthy CoreDNS, a Ready Karpenter
NodePool, and room for two CoreDNS replicas on separate EC2 nodes. Keep the
current Fargate profile and its CoreDNS selector through the rollout so the
original placement is available for rollback.

1. Upgrade the EKSCluster configuration to v0.10.1 or later. This release
   retains the Karpenter Release, NodePools, and EC2NodeClasses through
   readiness changes. Verify the cluster and Karpenter are healthy before
   changing the claim.

   If Crossplane reports a renderer digest conflict, keep the existing
   `hops-ops-aws-eks-clusterrender` Function name and pin its `spec.package`
   to `ghcr.io/hops-ops/aws-eks-cluster_render@sha256:<digest>`. Use the
   digest required by the new ConfigurationRevision. Update both package
   pins in Git and verify that the Configuration and Function are Healthy.
2. Make the Karpenter DNS policy change in its own commit in the management
   control plane's GitOps repository. The controller uses the Fargate host
   resolver, which allows it to provision EC2 even when cluster DNS is
   unavailable. [Karpenter DNS setup](https://karpenter.sh/docs/getting-started/getting-started-with-karpenter/)

   ```yaml
   spec:
     karpenter:
       values:
         dnsPolicy: Default
   ```

   Wait for the Karpenter Deployment rollout, then verify Karpenter can
   provision a new node. If the claim uses `overrideAllValues`, set
   `dnsPolicy` there and preserve the rest of the override.
3. In a second commit, update the managed CoreDNS add-on configuration. Merge
   these fields into any existing configuration, preserving the Corefile,
   replica count, and disruption settings. Use the label value of the
   intended Karpenter NodePool.

   ```yaml
   spec:
     addons:
       coredns:
         configurationValues: |-
           {"computeType":"ec2","nodeSelector":{"karpenter.sh/nodepool":"hops-apps"}}
   ```

   See [the resulting example](examples/eksclusters/coredns-on-karpenter.yaml).
4. Verify both CoreDNS Pods are Ready on EC2 nodes and the `kube-dns` Service
   has healthy endpoints. Check Kubernetes Service and external DNS lookups
   from both EC2 and Fargate. CoreDNS prefers separate nodes. After a drain,
   both replicas can run on the same node. Check the endpoints before
   draining another node.

For rollback, revert the CoreDNS commit first and confirm both replicas are
healthy on Fargate. Then revert the Karpenter DNS commit if you want the
previous resolver policy. The Fargate profile remains available for this
rollback. AWS Fargate profiles are immutable. Treat any selector cleanup as
a separate migration. [Fargate profile behavior](https://docs.aws.amazon.com/eks/latest/userguide/fargate-profile.html)

## Import

Use `managementPolicies` without `Delete` when adopting existing cluster
resources.

```yaml
apiVersion: aws.hops.ops.com.ai/v1alpha1
kind: EKSCluster
metadata:
  name: imported
  namespace: default
spec:
  managementPolicies: [Create, Observe, Update, LateInitialize]
  externalName: existing-standard-cluster
  clusterName: existing-standard-cluster
  region: us-east-2
  accountId: "123456789012"
  version: "1.35"
  ipFamily: ipv4
  subnetIds:
  - subnet-0000000000000000a
  - subnet-0000000000000000b
  iam:
    controlPlaneRole:
      externalName: existing-standard-cluster-controlplane
    nodeRole:
      externalName: existing-standard-cluster-node
  fargate:
    podExecutionRole:
      externalName: existing-standard-cluster-fargate
  kms:
    externalName: 12345678-1234-1234-1234-123456789012
  oidc:
    externalName: arn:aws:iam::123456789012:oidc-provider/oidc.eks.us-east-2.amazonaws.com/id/EXAMPLE
```

### Observe only, with zero planned change

To prove an existing cluster matches before managing it, import with
`managementPolicies: ["Observe"]` and state what is in AWS today.

**External names.** `externalName` (cluster), `iam.controlPlaneRole.externalName`,
`iam.nodeRole.externalName`, `fargate.podExecutionRole.externalName`,
`iam.nodeCniIpv6Policy.externalName` (names, not ARNs), `kms.externalName`
(key ID), `kms.alias.externalName`, `oidc.externalName` (ARN),
`fargate.additional[].name` (the profile) and
`fargate.additional[].podExecutionRole.externalName`,
`karpenter.interruptionQueue.externalName` (queue URL; the queue policy is
found by it too), `karpenter.interruptionQueue.rules.<name>.externalName`
(rule name; its target is found by it and by `target.forProvider.targetId`), and `karpenter.irsa.{role,policy}.externalName` and
`addons.ebsCsi.irsa.{role,policy}.externalName` for the nested IRSA roles and
policies. Role policy attachments need no field: the composition always writes
their external name, `<role name>/<policy ARN>`, which is how the provider
identifies them. A role with another name or a path is written with both
wherever its ARN appears.

**`forProvider`.** Each tagged resource takes a `forProvider` next to its
external name: the cluster (`spec.forProvider`), `iam.controlPlaneRole`,
`iam.nodeRole`, `iam.nodeCniIpv6Policy`, `fargate.podExecutionRole`, `fargate`
(the profile), `fargate.additional[]` and its `podExecutionRole`, `kms`, `oidc`,
`addons.<name>`, `addons.additional[]`, `karpenter.spotServiceLinkedRole`,
`karpenter.interruptionQueue`, `karpenter.interruptionQueue.policy`,
`karpenter.interruptionQueue.rules.<name>` and its `target`, and the nested IRSA
`karpenter.irsa.{role,policy}` and `addons.ebsCsi.irsa.{role,policy}`. The node
access entry has `iam.nodeRole.accessEntry.forProvider`, every other one
`accessEntries[].forProvider`. Each key replaces the
whole value the composition writes for that key, or adds one it does not
write. Leave it out to keep the composition's values.

| To state | Set |
|----------|-----|
| A resource's tags | `<resource>.forProvider.tags`: the complete tag map of that one resource. It replaces `Name`, the `hops.ops.com.ai/*` tags and `spec.tags`. `{}` means no tags |
| Authentication mode, creator admin | `forProvider.accessConfig` (whole block) |
| Encryption resources or key | `forProvider.encryptionConfig` (whole block, including `provider.keyArn`); no secrets encryption: `encryptionEnabled: false` |
| Encryption with a key that is not the cluster's own (shared, another account's, without an alias) | `encryptionEnabled: false` and `forProvider.encryptionConfig`: no Key or Alias, and the cluster is still encrypted with the key stated |
| KMS key description, deletion window | `kms.forProvider.description`, `kms.forProvider.deletionWindowInDays` |
| OIDC client IDs, thumbprints | `oidc.forProvider.clientIdList`, `oidc.forProvider.thumbprintList`; no IAM OIDC provider: `oidc.enabled: false` |
| Role trust policy, path | `<role>.forProvider.assumeRolePolicy`, `.path` |
| Node access entry type | `iam.nodeRole.accessEntry.forProvider.type`; the node role has no access entry: `iam.nodeRole.accessEntry.enabled: false` |
| No node role of the cluster's own | `iam.nodeRole.enabled: false`: no Role, policy attachments, IPv6 CNI Policy or access entry. Needs `karpenter.enabled: false` or `karpenter.release.enabled: false` |
| An access entry's tags | `iam.nodeRole.accessEntry.forProvider.tags`, `accessEntries[].forProvider.tags`. The composition writes none and `spec.tags` does not reach them: tags left out are removed once the entry is managed |
| Add-on conflict resolution | `addons.<name>.forProvider.resolveConflictsOnCreate`, `.resolveConflictsOnUpdate`; an add-on the cluster lacks: `addons.<name>.enabled: false` |
| An add-on without a field of its own | an entry of `addons.additional`: `name` as EKS knows it, `version`, `configurationValues`, `forProvider`. Its IAM role is not made here: `forProvider.serviceAccountRoleArn` or `forProvider.podIdentityAssociation` |
| An add-on's IAM role | `addons.<name>.forProvider.serviceAccountRoleArn` or `.podIdentityAssociation`. For `ebsCsi` the composition writes the role of its IRSA; for the others it writes none, and a role left out is removed once the add-on is managed |
| An EBS CSI driver without an IRSA made here | `addons.ebsCsi.irsa.enabled: false`: no IRSA, no wait for one, and `oidc.enabled` is not needed. Its role goes in `forProvider`, as above; with none, the driver has the node role's permissions |
| Several Fargate profiles | one in `fargate`, each other an entry of `fargate.additional`: `name`, `selectors`, `subnetIds`, `forProvider` |
| A pod execution role that is not the cluster's own (several clusters use it) | `fargate.podExecutionRole.arn`, or `fargate.additional[].podExecutionRole.arn`: the profile states it, and no Role or attachment is rendered |
| A Fargate profile with a role of its own | `fargate.additional[].podExecutionRole.externalName` and `.forProvider` |
| Karpenter that something else installed | `karpenter.release.enabled: false`: no Namespace, Helm release, EC2NodeClass or NodePool, also once `clusterAuth` is on |
| A Karpenter controller without an IRSA (EKS Pod Identity) | `karpenter.irsa.enabled: false` |
| Interruption rules with other names or targets | `karpenter.interruptionQueue.rules.<name>.externalName`, `.target.forProvider.targetId`; a rule AWS lacks: `.enabled: false`; one the composition lacks: any other `<name>` with `forProvider.eventPattern` |
| The queue policy | `karpenter.interruptionQueue.policy.forProvider.policy`; a queue without one: `policy.enabled: false` |
| The EC2 Spot service-linked role | `karpenter.spotServiceLinkedRole.forProvider.description`; imported by another cluster of the account, or not there: `karpenter.spotServiceLinkedRole.enabled: false` |
| EBS CSI and Karpenter IRSA policy documents | `addons.ebsCsi.irsa.policy.forProvider.policy`, `karpenter.irsa.policy.forProvider.policy` |

**ClusterAuth.** `ClusterAuth` ignores `managementPolicies`: it writes a
kubeconfig Secret for the cluster as soon as the cluster is observed. Set
`clusterAuth.enabled: false` for an Observe-only import. It defaults to `true`
because a managed cluster switched to `["Observe"]` still needs its
kubeconfig. Unlike `useExistingProviderConfigs`, it does not hand Karpenter and
storage to existing ProviderConfigs: nothing in the cluster is rendered.

**What `hops scan` writes.** None of these fields is written for a cluster that
does not need it.

- A cluster without an access entry for a node role. That is every cluster whose
  authentication mode is `CONFIG_MAP`, where EKS refuses access entries, and
  some in `API_AND_CONFIG_MAP`. When the role of one of its node groups has every
  policy this composition attaches: that role as `iam.nodeRole`, with
  `accessEntry.enabled: false`. Otherwise `iam.nodeRole.enabled: false`, and the
  node group's `EKSNodeGroup` imports its role. The mode itself is stated in
  `forProvider.accessConfig`.
- Every add-on other than vpc-cni, coredns, kube-proxy, eks-pod-identity-agent
  and aws-ebs-csi-driver: an entry of `addons.additional`, by name, with its
  version, tags and, when it has them, configuration values and roles.
- An EBS CSI add-on whose role this composition's IRSA would not render as it
  is: `addons.ebsCsi.irsa.enabled: false`, and the role or pod identity in its
  `forProvider`. That is a role with the AWS managed policy
  `AmazonEBSCSIDriverPolicy`, one without a customer managed policy, one another
  resource has imported, or none. No XR imports such a role, as each would add a
  policy that is not in AWS.
- A key that is not the cluster's own: `encryptionEnabled: false` and
  `forProvider.encryptionConfig`. The key is not imported.
- Fargate profiles: `fargate` and `fargate.additional`, each with its subnets. A
  pod execution role without `AmazonEKSFargatePodExecutionRolePolicy`, or one that
  another cluster has imported, is given by `arn`.
- Karpenter: `karpenter.enabled: true` with `release.enabled: false`, and only the
  parts that are in AWS. The queue is the one the controller's role may receive
  from, and the rules are the ones that send to it.

See `examples/eksclusters/import-observe.yaml`,
`examples/eksclusters/import-observe-access-entries.yaml`,
`examples/eksclusters/import-observe-config-map.yaml`,
`examples/eksclusters/import-observe-addons.yaml`,
`examples/eksclusters/import-observe-ebs-csi.yaml`,
`examples/eksclusters/import-observe-fargate.yaml` and
`examples/eksclusters/import-observe-karpenter.yaml`. The nested IRSA fields need an
`aws-irsa` release that has `role.forProvider` and `policy.forProvider`.

**Not importable yet.** ARNs outside the `aws` partition.

## Reuse in-cluster provider configs

For a self-managed EKS cluster with existing namespaced Kubernetes and Helm
ProviderConfigs, set `spec.useExistingProviderConfigs: true`. Both configs must
be in the claim's namespace and named after `spec.clusterName`. The EKS
Composition uses these configs for Karpenter and storage. It leaves the configs
in the care of their existing controller and skips generation of a kubeconfig.

For an existing claim, verify that the live provider configs use independent
credentials before enabling this setting. Crossplane then retires the generated
wrappers and ClusterAuth record. The default continues to generate kubeconfig
credentials for remote management.

## Defaults

| Field | Default |
| --- | --- |
| `privateAccess` | `true` |
| `publicAccess` | `false` |
| `ipFamily` | `ipv4` |
| `encryptionEnabled` | `true` |
| `oidc.enabled` | `true` |
| `fargate.enabled` | `true` |
| `fargate.profileName` | `bootstrap` |
| `fargate.subnetIds` | All cluster subnets; independent of EKS control-plane placement. |
| `fargate.additional` | `[]` |
| `karpenter.enabled` | `true` |
| `karpenter.release.enabled` | `true` |
| `karpenter.irsa.enabled` | `true` |
| `karpenter.spotServiceLinkedRole.enabled` | `true` |
| `karpenter.namespace` | `karpenter` |
| `karpenter.chartVersion` | `1.15.1` |
| `karpenter.interruptionQueue.enabled` | `true` |
| `karpenter.interruptionQueue.policy.enabled` | `true` |
| `karpenter.interruptionQueue.rules.*.enabled` | `true` |
| `karpenter.nodeClasses.default.name` | `hops-default` |
| `karpenter.nodePools.default.name` | `hops-apps` |
| `iam.nodeRole.enabled` | `true` |
| `iam.nodeRole.accessEntry.enabled` | `true` |
| `addons.*.enabled` | `true` |
| `addons.ebsCsi.irsa.enabled` | `true` |
| `addons.additional` | `[]` |
| `addons.coredns.configurationValues` | `{"computeType":"Fargate"}` |
| `storage.defaultClass.enabled` | `true` |

Default Karpenter requirements use spot capacity, Linux, and the
`karpenter.k8s.aws/instance-category` and
`karpenter.k8s.aws/instance-generation` labels.

## Test

```sh
make render:all
make validate:all
make test
```


## Single-AZ Fargate placement and migration

Set `fargate.subnetIds` to an existing private subnet in the desired worker/NAT AZ.
This affects only the Fargate profile; `subnetIds`/`subnetSelector` still configure
the EKS control plane. Omitted or empty Fargate subnet IDs preserve the previous
all-cluster-subnets behavior. Keep the worker NodePool zone aligned separately.

```yaml
fargate:
  profileName: a-bootstrap
  subnetIds: [subnet-0000000000000000a]
```

[AWS Fargate profiles are immutable](https://docs.aws.amazon.com/eks/latest/userguide/fargate-profile.html).
For an existing cluster, select a new `profileName` along with the subnet override.
The new explicit-subnet profile gets its own composition resource key and Usage
identities; the existing Karpenter Helm release stays rendered while it becomes
ready. Keep the existing CoreDNS add-on rendered too, even if its readiness or
observation temporarily disappears while the existing Karpenter release remains.
With Karpenter disabled, an observed CoreDNS add-on ID still retains that add-on.
A fresh cluster continues to wait for the Fargate profile before creating CoreDNS.
If IRSA observation is temporarily missing, retain the observed Helm values until
the role is observed again so its working role annotation is preserved.
The cluster, execution role and unrelated resources keep their identities.
First exclude `Delete` from the XR's managementPolicies in a separate apply, and
wait until the existing composed FargateProfile shows neither `Delete` nor `"*"`.
Only then change `profileName` and `subnetIds`. Changing all three together can
retire the old resource before its no-delete policy is applied, deleting its AWS
profile and stopping pods still using it. Do not try to
mutate the subnet list of a running `bootstrap` profile in place.

Wait for the new profile to be ACTIVE. Label the CoreDNS/Karpenter pod templates
with `eks.amazonaws.com/fargate-profile: a-bootstrap`, or use a name that sorts
before the old profile as AWS documents; recycle replicas one at a time and verify
their actual node AZ/profile and readiness. Retire the unused old AWS profile only
after no pod uses it. No DNS/Karpenter interruption or full migration is implied
by a matching render test. Pin an existing Karpenter chart version explicitly when
upgrading this configuration solely for placement support.
