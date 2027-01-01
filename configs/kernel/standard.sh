#!/usr/bin/env bash
# 由 build-kernel.sh 在架构默认配置上应用标准内核选项。

info "合并 kvm_guest.config 片段"
build_step "kernel_kvm_guest_config" "$LOG_DIR" "${make_cmd[@]}" kvm_guest.config

case "$ARCH" in
    i686|x86_64|aarch64|riscv64|loongarch64)
        standard_builtin=(
            BLK_DEV_SR ISO9660_FS JOLIET ZISOFS
            USB_SUPPORT USB USB_STORAGE USB_UAS EXFAT_FS
            ETHERNET NET_VENDOR_INTEL E1000 E1000E
            VETH BRIDGE VLAN_8021Q INET_DIAG INET_TCP_DIAG
            PVPANIC PVPANIC_PCI
            PCIEPORTBUS HOTPLUG_PCI HOTPLUG_PCI_PCIE

            # 命名空间、资源控制与文件访问监控
            CONFIGFS_FS SECURITYFS USER_NS MEMCG PSI CFS_BANDWIDTH
            BPF_SYSCALL BPF_JIT CGROUP_BPF
            FANOTIFY FANOTIFY_ACCESS_PERMISSIONS

            # 连接跟踪、NAT 与虚拟网络
            NETFILTER_ADVANCED NF_CONNTRACK NF_NAT
            NF_TABLES NF_TABLES_INET NFT_CT NFT_NAT NFT_MASQ
            NFT_REDIR NFT_REJECT NFT_LOG NFT_LIMIT
            NETFILTER_XTABLES NFT_COMPAT
            NETFILTER_XT_MATCH_ADDRTYPE NETFILTER_XT_MATCH_CONNTRACK
            NETFILTER_XT_MATCH_COMMENT NETFILTER_XT_MATCH_MULTIPORT
            NETFILTER_XT_TARGET_MASQUERADE
            BRIDGE_NETFILTER NET_SCH_FQ_CODEL VXLAN

            # 设备映射器、磁盘配额与文件系统
            MD BLK_DEV_DM DM_MULTIPATH
            DM_CRYPT CRYPTO_AES CRYPTO_XTS CRYPTO_SHA256
            DM_SNAPSHOT DM_THIN_PROVISIONING DM_VERITY DM_CACHE DM_RAID
            QUOTA TMPFS_QUOTA
            BTRFS_FS BTRFS_FS_POSIX_ACL XFS_FS XFS_POSIX_ACL
            F2FS_FS F2FS_FS_XATTR F2FS_FS_POSIX_ACL
            NFS_FS NFS_V3 NFS_V4 CIFS

            # KVM 宿主机和常用的 VirtIO 后端
            VIRTUALIZATION KVM VHOST_MENU VHOST_NET VHOST_VSOCK MACVLAN MACVTAP

            # 内存管理及标准包的调试信息策略
            TRANSPARENT_HUGEPAGE TRANSPARENT_HUGEPAGE_MADVISE
            KSM DEBUG_INFO_NONE

            # 进程及块设备 I/O 统计和限速
            TASKSTATS TASK_XACCT TASK_IO_ACCOUNTING TASK_DELAY_ACCT BLK_DEV_THROTTLING

            # 策略路由、网桥、连接跟踪和 UDP 诊断
            IP_ADVANCED_ROUTER IP_MULTIPLE_TABLES IPV6_MULTIPLE_TABLES
            BRIDGE_VLAN_FILTERING NF_CT_NETLINK NF_CONNTRACK_EVENTS NF_CONNTRACK_MARK
            NFT_FIB_IPV4 NFT_FIB_IPV6 NFT_FIB_INET INET_UDP_DIAG

            # PCI 直通和设备分配
            PCI_IOV PCIEAER IOMMU_SUPPORT IOMMUFD VFIO VFIO_PCI VFIO_DEVICE_CDEV
        )
        if [[ "$ARCH" == i686 ]]; then
            standard_builtin+=(M686)
        else
            standard_builtin+=(NUMA NUMA_BALANCING)
        fi
        # x86 和 arm64 另有传统的 VFIO Type1 后端。
        standard_disabled=(
            XEN KVM_XEN VFIO_NOIOMMU
            TRANSPARENT_HUGEPAGE_ALWAYS TRANSPARENT_HUGEPAGE_NEVER
            DEBUG_INFO_DWARF_TOOLCHAIN_DEFAULT DEBUG_INFO_DWARF4 DEBUG_INFO_DWARF5
        )
        case "$ARCH" in
            i686|x86_64)
                standard_builtin+=(
                    KVM_INTEL KVM_AMD INTEL_IOMMU INTEL_IOMMU_DEFAULT_ON
                    VIRTIO_IOMMU VFIO_GROUP VFIO_CONTAINER
                )
                if [[ "$ARCH" == x86_64 ]]; then
                    standard_builtin+=(AMD_IOMMU IRQ_REMAP)
                fi
                ;;
            aarch64)
                standard_builtin+=(ARM_SMMU ARM_SMMU_V3 VIRTIO_IOMMU VFIO_GROUP VFIO_CONTAINER)
                ;;
            riscv64|loongarch64)
                standard_disabled+=(VFIO_GROUP VFIO_CONTAINER)
                if [[ "$ARCH" == riscv64 ]]; then
                    standard_builtin+=(RISCV_IOMMU)
                fi
                ;;
        esac

        # 先清除 defconfig 里的互斥选项，再统一运行 olddefconfig。
        disable_args=()
        for option in "${standard_disabled[@]}"; do
            disable_args+=(-d "$option")
        done
        "${config_cmd[@]}" "${disable_args[@]}"
        configure_kernel_builtins "$SRC_DIR" "$BUILD_DIR" "$KERNEL_ARCH" "$CROSS_COMPILE" "$LOG_DIR" \
            "${standard_builtin[@]}"
        for option in "${standard_disabled[@]}"; do
            if grep -Eq "^CONFIG_$option=[ym]$" "$BUILD_DIR/.config"; then
                error "标准内核不应启用 CONFIG_$option"
            fi
        done
        ;;
esac
