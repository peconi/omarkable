# full/crypt

The early-unlock program (`/init`, `omk-cryptinit`) is built into omarkable's kernel and lives in the kernel repository (`peconi/omarkable-kernel`, `initramfs/`: the source, its host test as PID 1 and the mutation test). Its binary ships with each kernel release under the sha256 pin.

What stays here: `spike-tablet.sh`, the on-device check of the chip key (seal and unseal a test key with the CAAM, a damaged blob refused, the insecure-test-key count, throughput on throwaway data). Design: [docs/encryption-system.md](../../docs/encryption-system.md).
