import models.io.upbound.dev.meta.v1alpha1 as metav1alpha1

# Importing an existing standard EKS cluster with managementPolicies
# ["Observe"] must plan no change:
#   - every RolePolicyAttachment carries the external name the provider
#     identifies it by, <role name in AWS>/<policy ARN>;
#   - a forProvider stated for one resource replaces what the composition
#     writes, key by key (tags: the whole tag map of that one resource), and
#     reaches the nested IRSA XRs;
#   - no kubeconfig Secret is written when clusterAuth.enabled is false.
#
# assertResources compares maps as subsets, so every exact tag map is
# asserted together with its size: "(length(tags))".

_hops = "aws.hops.ops.com.ai/v1alpha1"
_iam = "iam.aws.m.upbound.io/v1beta1"
_eks = "eks.aws.m.upbound.io/v1beta1"
_kms = "kms.aws.m.upbound.io/v1beta1"
_sqs = "sqs.aws.m.upbound.io/v1beta1"
_events = "cloudwatchevents.aws.m.upbound.io/v1beta1"
_ready = [{type = "Ready", status = "True", reason = "Available"}]
_key_arn = "arn:aws:kms:us-east-1:123456789012:key/12345678-1234-1234-1234-123456789012"
_queue_url = "https://sqs.us-east-1.amazonaws.com/123456789012/legacy"
_aws_managed = "arn:aws:iam::aws:policy"
_empty_policy = """{"Version":"2012-10-17","Statement":[]}"""

# Tag keys and values YAML would read as something else if written unquoted.
_odd_tags = {
    "aws:cloudformation:stack-name" = "eksctl-prod/cluster: 1"
    "team/owner" = "platform team"
    "cost center" = "123"
    "enabled" = "true"
    "empty" = ""
    "null" = "null"
    "version" = "1.30"
    "note" = "a: b #c, {d} [e] 'f' \"g\""
    "yes" = "no"
}

_stamped = lambda name: str -> {str:str} {
    {
        Name = name
        team = "platform"
        "hops.ops.com.ai/managed" = "true"
        "hops.ops.com.ai/ekscluster" = "legacy"
    }
}

_observed = lambda apiVersion: str, kind: str, name: str, resource: str, status: {str:} -> any {
    {
        apiVersion = apiVersion
        kind = kind
        metadata = {
            name = name
            annotations = {
                "crossplane.io/composition-resource-name" = resource
                "gotemplating.fn.crossplane.io/composition-resource-name" = resource
            }
        }
        status = {conditions = _ready} | status
    }
}

_role = lambda suffix: str, resource: str -> any {
    _observed(_iam, "Role", "legacy-${suffix}", resource, {atProvider = {
        arn = "arn:aws:iam::123456789012:role/legacy-${suffix}"
        id = "legacy-${suffix}"
    }})
}

_cp_role = _role("controlplane", "iam-role-controlplane")
_node_role = _role("node", "iam-role-node")
_fargate_role = _role("fargate", "iam-role-fargate")
_key = _observed(_kms, "Key", "legacy-secrets", "kms-key", {atProvider = {
    arn = _key_arn
    keyId = "12345678-1234-1234-1234-123456789012"
}})
_queue = _observed(_sqs, "Queue", "legacy-karpenter", "karpenter-queue", {atProvider = {
    arn = "arn:aws:sqs:us-east-1:123456789012:legacy"
    url = _queue_url
}})
_cluster = _observed(_eks, "Cluster", "legacy", "cluster", {atProvider = {
    endpoint = "https://EXAMPLE.gr7.us-east-1.eks.amazonaws.com"
    id = "legacy"
    identity = [{oidc = [{issuer = "https://oidc.eks.us-east-1.amazonaws.com/id/EXAMPLE"}]}]
    vpcConfig = {
        clusterSecurityGroupId = "sg-0123456789abcdef0"
        subnetIds = ["subnet-aaa", "subnet-bbb"]
    }
}})
_oidc_provider = _observed(_iam, "OpenIDConnectProvider", "legacy", "oidc-provider", {
    atProvider.arn = "arn:aws:iam::123456789012:oidc-provider/oidc.eks.us-east-1.amazonaws.com/id/EXAMPLE"
})
_fargate_profile = _observed(_eks, "FargateProfile", "legacy-bootstrap", "fargate-profile", {atProvider = {
    arn = "arn:aws:eks:us-east-1:123456789012:fargateprofile/legacy/bootstrap/1234567890"
    id = "legacy:bootstrap"
}})
_ebs_irsa = _observed(_hops, "IRSA", "legacy-ebs-csi", "ebs-csi-irsa", {role = {
    arn = "arn:aws:iam::123456789012:role/legacy-ebs-csi"
    name = "legacy-ebs-csi"
}})
_all_observed = [
    _cp_role, _node_role, _fargate_role, _key, _queue, _cluster, _oidc_provider, _fargate_profile, _ebs_irsa
]

_test = lambda name: str, overrides: {str:}, observed: [any], assertions: [any] -> any {
    metav1alpha1.CompositionTest {
        metadata.name = name
        spec = {
            compositionPath = "apis/eksclusters/composition.yaml"
            xrdPath = "apis/eksclusters/definition.yaml"
            timeoutSeconds = 120
            validate = False
            xr = {
                apiVersion = _hops
                kind = "EKSCluster"
                metadata.name = "legacy"
                spec = {
                    clusterName = "legacy"
                    region = "us-east-1"
                    accountId = "123456789012"
                    version = "1.35"
                    ipFamily = "ipv4"
                    subnetIds = ["subnet-aaa", "subnet-bbb"]
                    tags = {team = "platform"}
                } | overrides
            }
            observedResources = observed
            assertResources = assertions
        }
    }
}

_attachment = lambda name: str, externalName: str -> any {
    {
        apiVersion = _iam
        kind = "RolePolicyAttachment"
        metadata = {
            name = "legacy-${name}"
            annotations = {"crossplane.io/external-name" = externalName}
        }
        spec.managementPolicies = ["Observe"]
    }
}

_exact_tags = lambda apiVersion: str, kind: str, name: str, tags: {str:str} -> any {
    {
        apiVersion = apiVersion
        kind = kind
        metadata.name = name
        spec.forProvider = {
            tags = tags
            "(length(tags))" = len(tags)
        }
    }
}

_no_external_name = {"(contains(keys(@), 'crossplane.io/external-name'))" = False}

# How many resources of each kind the XR composes: what is absent shows here.
_composed = lambda counts: {str:int} -> any {
    {
        apiVersion = _hops
        kind = "EKSCluster"
        metadata.name = "legacy"
        spec.crossplane = {"(length(resourceRefs[?kind == '${kind}']))" = count for kind, count in counts}
    }
}

_cp = "eksctl-legacy-cluster-ServiceRole-1A2B3C"
_node = "legacy-nodes"
_fargate = "legacy-fargate-pods"

_addons = ["vpc-cni", "coredns", "kube-proxy", "pod-identity-agent", "ebs-csi"]
_rules = ["spot-interruption", "rebalance", "instance-state-change", "scheduled-change"]

_items = [
    # Adopted roles and policy keep their names in AWS: the attachments are
    # found by them. AWS managed policies and a customer managed policy with a
    # path (the IPv6 CNI policy).
    _test("import-attachment-external-names", {
        managementPolicies = ["Observe"]
        ipFamily = "ipv6"
        iam = {
            controlPlaneRole.externalName = _cp
            nodeRole.externalName = _node
            nodeCniIpv6Policy = {externalName = "LegacyCniIpv6", forProvider.path = "/eks/"}
        }
        fargate.podExecutionRole.externalName = _fargate
    }, [_cp_role], [
        _attachment("cp-cluster", "${_cp}/${_aws_managed}/AmazonEKSClusterPolicy")
        _attachment("node-worker", "${_node}/${_aws_managed}/AmazonEKSWorkerNodePolicy")
        _attachment("node-ecr", "${_node}/${_aws_managed}/AmazonEC2ContainerRegistryPullOnly")
        _attachment("node-cni-ipv6", "${_node}/arn:aws:iam::123456789012:policy/eks/LegacyCniIpv6")
        _attachment("fargate-pod-execution", "${_fargate}/${_aws_managed}/AmazonEKSFargatePodExecutionRolePolicy")
        {
            apiVersion = _iam
            kind = "Policy"
            metadata = {
                name = "legacy-node-cni-ipv6"
                annotations = {"crossplane.io/external-name" = "LegacyCniIpv6"}
            }
            spec.forProvider.path = "/eks/"
        }
    ])

    # Without external names the roles and policy are named after the managed
    # resources, and so are the attachments.
    _test("attachment-external-names-default-names-ipv6", {
        managementPolicies = ["Observe"]
        ipFamily = "ipv6"
    }, [_cp_role], [
        _attachment("cp-cluster", "legacy-controlplane/${_aws_managed}/AmazonEKSClusterPolicy")
        _attachment("node-cni-ipv6", "legacy-node/arn:aws:iam::123456789012:policy/legacy-node-cni-ipv6")
        _attachment("fargate-pod-execution", "legacy-fargate/${_aws_managed}/AmazonEKSFargatePodExecutionRolePolicy")
    ])
    _test("attachment-external-names-default-names-ipv4", {
        managementPolicies = ["Observe"]
    }, [_cp_role], [
        _attachment("node-cni", "legacy-node/${_aws_managed}/AmazonEKS_CNI_Policy")
        _attachment("node-ecr", "legacy-node/${_aws_managed}/AmazonEC2ContainerRegistryPullOnly")
    ])

    # A node role with another name and a path: its ARN is written with both
    # where the composition computes it (Karpenter's PassRole statement).
    _test("import-node-role-arn-follows-name-and-path", {
        iam.nodeRole = {externalName = _node, forProvider.path = "/eks/"}
    }, _all_observed, [
        {
            apiVersion = _hops
            kind = "IRSA"
            metadata.name = "legacy-karpenter"
            spec.policy = {
                "(contains(document, '\"Resource\": \"arn:aws:iam::123456789012:role/eks/legacy-nodes\"'))" = True
            }
        }
    ])

    # forProvider.tags is the whole tag map of that one resource: nothing the
    # composition stamps survives, and odd strings arrive intact. The nested
    # IRSA XRs receive theirs as role.forProvider and policy.forProvider.
    _test("import-tags-replace-stamped-tags", {
        managementPolicies = ["Observe"]
        ipFamily = "ipv6"
        externalName = "legacy"
        forProvider.tags = _odd_tags
        iam = {
            controlPlaneRole.forProvider.tags = _odd_tags
            nodeRole.forProvider.tags = {}
            nodeCniIpv6Policy.forProvider.tags = {Owner = "data"}
        }
        kms.forProvider.tags = {}
        oidc.forProvider.tags = {}
        fargate = {
            forProvider.tags = _odd_tags
            podExecutionRole.forProvider.tags = {}
        }
        addons = {
            vpcCni.forProvider.tags = _odd_tags
            coredns.forProvider.tags = {}
            kubeProxy.forProvider.tags = {}
            podIdentityAgent.forProvider.tags = {Owner = "data"}
            ebsCsi = {
                forProvider.tags = {}
                irsa = {
                    role.forProvider.tags = _odd_tags
                    policy.forProvider.tags = {}
                }
            }
        }
        karpenter = {
            irsa = {
                role.forProvider.tags = {}
                policy.forProvider.tags = _odd_tags
            }
            interruptionQueue = {
                forProvider.tags = _odd_tags
                rules = {
                    "spot-interruption" = {forProvider.tags = _odd_tags}
                    "rebalance" = {forProvider.tags = {}}
                    "instance-state-change" = {forProvider.tags = {}}
                    "scheduled-change" = {forProvider.tags = {Owner = "data"}}
                }
            }
        }
    }, _all_observed, [
        _exact_tags(_eks, "Cluster", "legacy", _odd_tags)
        _exact_tags(_iam, "Role", "legacy-controlplane", _odd_tags)
        _exact_tags(_iam, "Role", "legacy-node", {})
        _exact_tags(_iam, "Role", "legacy-fargate", {})
        _exact_tags(_iam, "Policy", "legacy-node-cni-ipv6", {Owner = "data"})
        _exact_tags(_kms, "Key", "legacy-secrets", {})
        _exact_tags(_iam, "OpenIDConnectProvider", "legacy", {})
        _exact_tags(_eks, "FargateProfile", "legacy-bootstrap", _odd_tags)
        _exact_tags(_eks, "Addon", "legacy-vpc-cni", _odd_tags)
        _exact_tags(_eks, "Addon", "legacy-coredns", {})
        _exact_tags(_eks, "Addon", "legacy-kube-proxy", {})
        _exact_tags(_eks, "Addon", "legacy-pod-identity-agent", {Owner = "data"})
        _exact_tags(_eks, "Addon", "legacy-ebs-csi", {})
        _exact_tags(_sqs, "Queue", "legacy-karpenter", _odd_tags)
        _exact_tags(_events, "Rule", "legacy-karpenter-spot-interruption", _odd_tags)
        _exact_tags(_events, "Rule", "legacy-karpenter-rebalance", {})
        _exact_tags(_events, "Rule", "legacy-karpenter-instance-state-change", {})
        _exact_tags(_events, "Rule", "legacy-karpenter-scheduled-change", {Owner = "data"})
        {
            apiVersion = _hops
            kind = "IRSA"
            metadata.name = "legacy-karpenter"
            spec = {
                role.forProvider = {"(length(tags))" = 0}
                policy.forProvider = {tags = _odd_tags, "(length(tags))" = len(_odd_tags)}
            }
        }
        {
            apiVersion = _hops
            kind = "IRSA"
            metadata.name = "legacy-ebs-csi"
            spec = {
                role.forProvider = {tags = _odd_tags, "(length(tags))" = len(_odd_tags)}
                policy.forProvider = {"(length(tags))" = 0}
            }
        }
    ])

    # No forProvider: exactly the tags the composition has always written,
    # and the nested IRSA XRs are given no forProvider.
    _test("tags-absent-unchanged", {
        ipFamily = "ipv6"
    }, _all_observed, [
        _exact_tags(_eks, "Cluster", "legacy", _stamped("legacy"))
        _exact_tags(_iam, "Role", "legacy-controlplane", _stamped("legacy-controlplane"))
        _exact_tags(_iam, "Role", "legacy-node", _stamped("legacy-node"))
        _exact_tags(_iam, "Role", "legacy-fargate", _stamped("legacy-fargate"))
        _exact_tags(_iam, "Policy", "legacy-node-cni-ipv6", _stamped("legacy-node-cni-ipv6"))
        _exact_tags(_kms, "Key", "legacy-secrets", _stamped("legacy-secrets"))
        _exact_tags(_iam, "OpenIDConnectProvider", "legacy", _stamped("legacy"))
        _exact_tags(_eks, "FargateProfile", "legacy-bootstrap", _stamped("legacy-bootstrap"))
        _exact_tags(_sqs, "Queue", "legacy-karpenter", _stamped("legacy"))
    ] + [
        _exact_tags(_eks, "Addon", "legacy-${a}", _stamped("legacy-${a}")) for a in _addons
    ] + [
        _exact_tags(_events, "Rule", "legacy-karpenter-${r}", _stamped("legacy-karpenter-${r}")) for r in _rules
    ] + [
        {
            apiVersion = _hops
            kind = "IRSA"
            metadata.name = "legacy-${i}"
            spec = {
                tags = _stamped("legacy-${i}")
                "(length(tags))" = 4
                role = {"(contains(keys(@), 'forProvider'))" = False}
                policy = {"(contains(keys(@), 'forProvider'))" = False}
            }
        } for i in ["karpenter", "ebs-csi"]
    ])

    # Values the composition fixes, stated by an import.
    _test("import-fixed-values-stated", {
        managementPolicies = ["Observe"]
        forProvider = {
            accessConfig = {
                authenticationMode = "API_AND_CONFIG_MAP"
                bootstrapClusterCreatorAdminPermissions = False
            }
            encryptionConfig = {
                provider.keyArn = _key_arn
                resources = ["secrets"]
            }
        }
        kms = {
            forProvider = {description = "legacy: secrets", deletionWindowInDays = 30}
            alias.externalName = "alias/eks/legacy"
        }
        iam = {
            controlPlaneRole.forProvider.assumeRolePolicy = _empty_policy
            nodeRole.accessEntry.forProvider.type = "EC2_WINDOWS"
        }
        oidc.forProvider = {
            clientIdList = ["sts.amazonaws.com", "legacy"]
            thumbprintList = ["06b25927c42a721631c1efd9431e648fa62e1e39"]
        }
        addons = {
            vpcCni.forProvider = {
                resolveConflictsOnCreate = "NONE"
                resolveConflictsOnUpdate = "PRESERVE"
            }
            ebsCsi.irsa = {
                role = {externalName = "LegacyEbsCsiRole", forProvider.assumeRolePolicy = _empty_policy}
                policy = {
                    externalName = "LegacyEbsCsi"
                    forProvider = {path = "/eks/", policy = _empty_policy}
                }
            }
        }
        karpenter.interruptionQueue.externalName = _queue_url
    }, _all_observed, [
        {
            apiVersion = _eks
            kind = "Cluster"
            metadata.name = "legacy"
            spec.forProvider = {
                accessConfig = {
                    authenticationMode = "API_AND_CONFIG_MAP"
                    bootstrapClusterCreatorAdminPermissions = False
                }
                encryptionConfig = {provider.keyArn = _key_arn, resources = ["secrets"]}
            }
        }
        {
            apiVersion = _kms
            kind = "Key"
            metadata.name = "legacy-secrets"
            spec.forProvider = {description = "legacy: secrets", deletionWindowInDays = 30}
        }
        {
            apiVersion = _kms
            kind = "Alias"
            metadata = {
                name = "legacy-secrets"
                annotations = {"crossplane.io/external-name" = "alias/eks/legacy"}
            }
        }
        {
            apiVersion = _iam
            kind = "Role"
            metadata.name = "legacy-controlplane"
            spec.forProvider.assumeRolePolicy = _empty_policy
        }
        {
            apiVersion = _eks
            kind = "AccessEntry"
            metadata.name = "legacy-node-access"
            spec.forProvider.type = "EC2_WINDOWS"
        }
        {
            apiVersion = _iam
            kind = "OpenIDConnectProvider"
            metadata.name = "legacy"
            spec.forProvider = {
                clientIdList = ["sts.amazonaws.com", "legacy"]
                "(length(clientIdList))" = 2
                thumbprintList = ["06b25927c42a721631c1efd9431e648fa62e1e39"]
                "(length(thumbprintList))" = 1
            }
        }
        {
            apiVersion = _eks
            kind = "Addon"
            metadata.name = "legacy-vpc-cni"
            spec.forProvider = {
                resolveConflictsOnCreate = "NONE"
                resolveConflictsOnUpdate = "PRESERVE"
            }
        }
        {
            apiVersion = _hops
            kind = "IRSA"
            metadata.name = "legacy-ebs-csi"
            spec = {
                managementPolicies = ["Observe"]
                role = {externalName = "LegacyEbsCsiRole", forProvider.assumeRolePolicy = _empty_policy}
                policy = {
                    externalName = "LegacyEbsCsi"
                    forProvider = {path = "/eks/", policy = _empty_policy}
                }
            }
        }
        {
            apiVersion = _sqs
            kind = "QueuePolicy"
            metadata = {
                name = "legacy-karpenter"
                annotations = {"crossplane.io/external-name" = _queue_url}
            }
        }
    ])

    # Nothing stated: the values the composition has always written.
    _test("fixed-values-absent-unchanged", {}, _all_observed, [
        {
            apiVersion = _eks
            kind = "Cluster"
            metadata.name = "legacy"
            spec.forProvider = {
                accessConfig = {
                    authenticationMode = "API"
                    bootstrapClusterCreatorAdminPermissions = True
                }
                encryptionConfig = {provider.keyArn = _key_arn, resources = ["secrets"]}
            }
        }
        {
            apiVersion = _kms
            kind = "Key"
            metadata.name = "legacy-secrets"
            spec.forProvider = {
                description = "Encryption key for EKS secrets in cluster legacy"
                deletionWindowInDays = 7
            }
        }
        {
            apiVersion = _kms
            kind = "Alias"
            metadata = {name = "legacy-secrets", annotations = _no_external_name}
        }
        {
            apiVersion = _eks
            kind = "AccessEntry"
            metadata.name = "legacy-node-access"
            spec.forProvider.type = "EC2_LINUX"
        }
        {
            apiVersion = _iam
            kind = "OpenIDConnectProvider"
            metadata.name = "legacy"
            spec.forProvider = {
                clientIdList = ["sts.amazonaws.com"]
                thumbprintList = ["9e99a48a9960b14926bb7f3b02e22da2b0ab7280"]
            }
        }
        {
            apiVersion = _eks
            kind = "Addon"
            metadata.name = "legacy-vpc-cni"
            spec.forProvider = {
                resolveConflictsOnCreate = "OVERWRITE"
                resolveConflictsOnUpdate = "OVERWRITE"
            }
        }
        {
            apiVersion = _hops
            kind = "IRSA"
            metadata.name = "legacy-karpenter"
            spec.policy = {
                "(contains(document, '\"Resource\": \"arn:aws:iam::123456789012:role/legacy-node\"'))" = True
            }
        }
        {
            apiVersion = _sqs
            kind = "QueuePolicy"
            metadata = {name = "legacy-karpenter", annotations = _no_external_name}
        }
        # The ClusterAuth is rendered unless switched off.
        {
            apiVersion = _eks
            kind = "ClusterAuth"
            metadata.name = "legacy"
        }
    ])

    # An Observe-only import switches the ClusterAuth off: no kubeconfig
    # Secret is written for a cluster that is only being observed.
    _test("import-cluster-auth-disabled", {
        managementPolicies = ["Observe"]
        clusterAuth.enabled = False
    }, _all_observed, [
        {
            apiVersion = _eks
            kind = "Cluster"
            metadata.name = "legacy"
        }
        {
            apiVersion = _hops
            kind = "EKSCluster"
            metadata.name = "legacy"
            spec.crossplane = {
                "(length(resourceRefs[?kind == 'ClusterAuth']))" = 0
                "(length(resourceRefs[?kind == 'Cluster']))" = 1
            }
        }
    ])

    # accessEntries[].forProvider adds what the composition does not write,
    # or replaces what it does; its tags are that entry's whole tag map, which
    # spec.tags never reaches. The entry without one gets what it always has.
    _test("import-access-entry-forprovider", {
        managementPolicies = ["Observe"]
        accessEntries = [
            {principalArn = "arn:aws:iam::123456789012:role/Tagged", forProvider = {tags = _odd_tags, type = "HYBRID_LINUX"}}
            {principalArn = "arn:aws:iam::123456789012:role/Plain", kubernetesGroups = ["viewers"]}
        ]
    }, _all_observed, [
        _exact_tags(_eks, "AccessEntry", "legacy-custom-0", _odd_tags)
        {
            apiVersion = _eks
            kind = "AccessEntry"
            metadata.name = "legacy-custom-0"
            spec.forProvider = {
                principalArn = "arn:aws:iam::123456789012:role/Tagged"
                type = "HYBRID_LINUX"
            }
        }
        {
            apiVersion = _eks
            kind = "AccessEntry"
            metadata.name = "legacy-custom-1"
            spec.forProvider = {
                "(sort(keys(@)))" = ["clusterName", "kubernetesGroups", "principalArn", "region", "type"]
                principalArn = "arn:aws:iam::123456789012:role/Plain"
                type = "STANDARD"
            }
        }
    ])

    # A cluster from before access entries (authentication mode CONFIG_MAP)
    # without a node role of its own: its node groups bring theirs. Neither
    # the role, nor what is attached to it, nor its access entry is rendered.
    _test("import-without-node-role", {
        managementPolicies = ["Observe"]
        forProvider.accessConfig = {
            authenticationMode = "CONFIG_MAP"
            bootstrapClusterCreatorAdminPermissions = True
        }
        iam.nodeRole.enabled = False
        fargate.enabled = False
        karpenter.enabled = False
    }, [_cp_role, _key, _cluster], [
        {
            apiVersion = _eks
            kind = "Cluster"
            metadata.name = "legacy"
            spec.forProvider.accessConfig.authenticationMode = "CONFIG_MAP"
        }
        _attachment("cp-cluster", "legacy-controlplane/${_aws_managed}/AmazonEKSClusterPolicy")
        _composed({Role = 1, RolePolicyAttachment = 1, Policy = 0, AccessEntry = 0, Cluster = 1})
    ])
    # Nor the IPv6 CNI policy, which only that role uses.
    _test("import-without-node-role-ipv6", {
        managementPolicies = ["Observe"]
        ipFamily = "ipv6"
        iam.nodeRole.enabled = False
        fargate.enabled = False
        karpenter.enabled = False
    }, [_cp_role, _key, _cluster], [
        _composed({Role = 1, RolePolicyAttachment = 1, Policy = 0, AccessEntry = 0})
    ])

    # The same cluster with a node role: the role and its attachments are
    # imported and only the access entry is left out. The entries stated in
    # accessEntries stay.
    _test("import-without-node-access-entry", {
        managementPolicies = ["Observe"]
        iam.nodeRole = {externalName = _node, accessEntry.enabled = False}
        accessEntries = [{principalArn = "arn:aws:iam::123456789012:role/Admins"}]
        fargate.enabled = False
        karpenter.enabled = False
    }, _all_observed, [
        {
            apiVersion = _iam
            kind = "Role"
            metadata = {name = "legacy-node", annotations = {"crossplane.io/external-name" = _node}}
        }
        _attachment("node-worker", "${_node}/${_aws_managed}/AmazonEKSWorkerNodePolicy")
        {
            apiVersion = _eks
            kind = "AccessEntry"
            metadata.name = "legacy-custom-0"
        }
        _composed({Role = 2, RolePolicyAttachment = 4, AccessEntry = 1})
    ])

    # Without the node role there is no access entry for it, whatever
    # accessEntry says; and true, said out loud, is the default.
    _test("no-node-access-entry-without-node-role", {
        iam.nodeRole = {enabled = False, accessEntry.enabled = True}
        fargate.enabled = False
        karpenter.enabled = False
    }, [_cp_role, _key, _cluster], [
        _composed({Role = 1, AccessEntry = 0})
    ])
    _test("node-role-enabled-true-is-the-default", {
        iam.nodeRole = {enabled = True, accessEntry.enabled = True}
    }, _all_observed, [
        _composed({Role = 3, RolePolicyAttachment = 5, AccessEntry = 1})
    ])

    # Add-ons without a field of their own, by their name in EKS. forProvider
    # does for them what it does for the five; a name Kubernetes would refuse
    # is only changed in the name of the managed resource.
    _test("import-additional-addons", {
        managementPolicies = ["Observe"]
        addons.additional = [
            {
                name = "amazon-cloudwatch-observability"
                version = "v4.1.0-eksbuild.1"
                configurationValues = """{"containerLogs":{"enabled":false}}"""
                forProvider = {
                    tags = _odd_tags
                    resolveConflictsOnCreate = "NONE"
                    podIdentityAssociation = [{roleArn = "arn:aws:iam::123456789012:role/agent", serviceAccount = "cloudwatch-agent"}]
                }
            }
            {name = "stormforge_optimize-Live"}
        ]
    }, _all_observed, [
        _exact_tags(_eks, "Addon", "legacy-amazon-cloudwatch-observability", _odd_tags)
        {
            apiVersion = _eks
            kind = "Addon"
            metadata.name = "legacy-amazon-cloudwatch-observability"
            spec = {
                managementPolicies = ["Observe"]
                forProvider = {
                    addonName = "amazon-cloudwatch-observability"
                    addonVersion = "v4.1.0-eksbuild.1"
                    clusterName = "legacy"
                    configurationValues = """{"containerLogs":{"enabled":false}}"""
                    region = "us-east-1"
                    resolveConflictsOnCreate = "NONE"
                    resolveConflictsOnUpdate = "OVERWRITE"
                    podIdentityAssociation = [{roleArn = "arn:aws:iam::123456789012:role/agent", serviceAccount = "cloudwatch-agent"}]
                }
            }
        }
        # Nothing but its name: what the composition writes for any add-on.
        _exact_tags(_eks, "Addon", "legacy-stormforge-optimize-live", _stamped("legacy-stormforge-optimize-live"))
        {
            apiVersion = _eks
            kind = "Addon"
            metadata.name = "legacy-stormforge-optimize-live"
            spec.forProvider = {
                "(sort(keys(@)))" = ["addonName", "clusterName", "region", "resolveConflictsOnCreate", "resolveConflictsOnUpdate", "tags"]
                addonName = "stormforge_optimize-Live"
            }
        }
        _composed({Addon = 7})
    ])

    # Like the five, they wait for the cluster and are deleted before it.
    _test("additional-addons-wait-for-the-cluster", {
        addons.additional = [{name = "metrics-server"}]
    }, [_cp_role, _node_role, _key], [
        _composed({Addon = 0})
    ])
    _test("additional-addons-are-deleted-before-the-cluster", {
        addons.additional = [{name = "metrics-server"}]
    }, _all_observed + [_observed(_eks, "Addon", "legacy-metrics-server", "addon-metrics-server", {})], [
        {
            apiVersion = "protection.crossplane.io/v1beta1"
            kind = "Usage"
            metadata.name = "legacy-delete-addon-metrics-server-before-cluster"
            spec = {
                of.resourceRef.name = "legacy"
                by.resourceRef.name = "legacy-metrics-server"
            }
        }
    ])

    # An EBS CSI driver whose role has the policy AWS manages, or that gets
    # its permissions another way: no IRSA is rendered, no OIDC provider is
    # needed, and the add-on does not wait for a role. What it has instead is
    # stated in forProvider.
    _test("import-ebs-csi-without-irsa", {
        managementPolicies = ["Observe"]
        oidc.enabled = False
        fargate.enabled = False
        karpenter.enabled = False
        addons.ebsCsi = {
            irsa.enabled = False
            forProvider = {
                serviceAccountRoleArn = "arn:aws:iam::123456789012:role/AmazonEKS_EBS_CSI_DriverRole"
                tags = {}
            }
        }
    }, [_cp_role, _node_role, _key, _cluster], [
        _exact_tags(_eks, "Addon", "legacy-ebs-csi", {})
        {
            apiVersion = _eks
            kind = "Addon"
            metadata.name = "legacy-ebs-csi"
            spec.forProvider.serviceAccountRoleArn = "arn:aws:iam::123456789012:role/AmazonEKS_EBS_CSI_DriverRole"
        }
        _composed({Addon = 5, IRSA = 0, OpenIDConnectProvider = 0})
    ])
    # With neither a role nor a pod identity, none is stated.
    _test("import-ebs-csi-without-a-role", {
        managementPolicies = ["Observe"]
        karpenter.enabled = False
        addons.ebsCsi.irsa.enabled = False
    }, _all_observed, [
        {
            apiVersion = _eks
            kind = "Addon"
            metadata.name = "legacy-ebs-csi"
            spec.forProvider = {"(contains(keys(@), 'serviceAccountRoleArn'))" = False}
        }
        _composed({IRSA = 0})
    ])
    # Said out loud, true is the default: the add-on waits for its role, and
    # an add-on that is off has no IRSA whatever irsa says.
    _test("ebs-csi-irsa-enabled-true-is-the-default", {
        addons.ebsCsi.irsa.enabled = True
    }, _all_observed, [
        {
            apiVersion = _eks
            kind = "Addon"
            metadata.name = "legacy-ebs-csi"
            spec.forProvider.serviceAccountRoleArn = "arn:aws:iam::123456789012:role/legacy-ebs-csi"
        }
        _composed({Addon = 5, IRSA = 2})
    ])
    _test("ebs-csi-waits-for-its-irsa", {
        addons.ebsCsi.irsa.enabled = True
    }, [_cp_role, _node_role, _fargate_role, _key, _cluster, _oidc_provider, _fargate_profile], [
        _composed({Addon = 4, IRSA = 2})
    ])
    _test("no-irsa-for-an-ebs-csi-that-is-off", {
        addons.ebsCsi = {enabled = False, irsa.enabled = True}
        karpenter.enabled = False
    }, _all_observed, [
        _composed({Addon = 4, IRSA = 0})
    ])

    # The other four state a role of their own the same way.
    _test("import-add-on-role", {
        managementPolicies = ["Observe"]
        addons = {
            vpcCni.forProvider.serviceAccountRoleArn = "arn:aws:iam::123456789012:role/vpc-cni"
            kubeProxy.forProvider.tags = {}
        }
    }, _all_observed, [
        {
            apiVersion = _eks
            kind = "Addon"
            metadata.name = "legacy-vpc-cni"
            spec.forProvider.serviceAccountRoleArn = "arn:aws:iam::123456789012:role/vpc-cni"
        }
        {
            apiVersion = _eks
            kind = "Addon"
            metadata.name = "legacy-kube-proxy"
            spec.forProvider = {"(contains(keys(@), 'serviceAccountRoleArn'))" = False}
        }
    ])
]

items = _items
