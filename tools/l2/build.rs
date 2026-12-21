//! Compiles each library under test into a static archive with the build's paideia-as.
use std::path::{Path, PathBuf};
use std::process::Command;

// Link order: a library precedes the libraries it calls (libpdx-pds-parser calls libpdx-unicode-tables).
const LIBS: &[&str] = &["libpdx-pds-parser", "libpdx-unicode-tables", "libpdx-pipeline-rt", "libpdx-volume"];
// Kernel files a test checks against a library. The test that pulls one in defines every other kernel
// symbol it references.
const KERNEL_SRCS: &[&str] = &[
    "src/kernel/core/fs/pdxfs/superblock_sig.pdx",
    "src/kernel/core/cap/pipeline_edge_boundary.pdx",
    "src/kernel/core/fs/pdxfs/block_crypt.pdx",
    "src/kernel/core/cap/mint.pdx",
    "src/kernel/core/cap/table.pdx",
    "src/kernel/core/cap/cspace_handles.pdx",
    "src/kernel/core/cap/cap_grant.pdx",
    "src/kernel/core/ipc/endpoint_table.pdx",
    "src/kernel/core/ipc/payload_arena.pdx",
];

fn main() {
    let root = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../..").canonicalize().unwrap();
    let out = PathBuf::from(std::env::var("OUT_DIR").unwrap());
    println!("cargo:rerun-if-env-changed=PAIDEIA_AS");
    let pas = match std::env::var("PAIDEIA_AS") {
        Ok(p) => p,
        Err(_) => {
            let o = Command::new(root.join("tools/lib/find-paideia-as.sh")).current_dir(&root).output().unwrap();
            assert!(o.status.success(), "find-paideia-as.sh: {}", String::from_utf8_lossy(&o.stderr));
            String::from_utf8(o.stdout).unwrap().trim().to_string()
        }
    };
    println!("cargo:rerun-if-changed={pas}");
    for lib in LIBS {
        let src = root.join("tools/user").join(lib).join("src");
        println!("cargo:rerun-if-changed={}", src.display());
        let mut objs = Vec::new();
        for entry in std::fs::read_dir(&src).unwrap() {
            let p = entry.unwrap().path();
            if p.extension().is_some_and(|e| e == "pdx") {
                let obj = out.join(format!("{lib}-{}.o", p.file_stem().unwrap().to_string_lossy()));
                compile(&pas, &p, &obj);
                objs.push(obj);
            }
        }
        archive(&out, lib, &objs);
    }
    // libpdx-volume reads kernel numbers from KernelIface. Weak: the kernel files below define the same
    // KIND_*/CAP_GRANT_*/H_* names, with the same values (the module is generated from them).
    let kif = root.join("tools/user/kernel-iface/src/kernel_iface.pdx");
    println!("cargo:rerun-if-changed={}", kif.display());
    let kif_obj = out.join("kernel_iface.o");
    compile(&pas, &kif, &kif_obj);
    let st = Command::new("objcopy").arg("--weaken").arg(&kif_obj).status().unwrap();
    assert!(st.success(), "objcopy --weaken failed for kernel_iface.o");
    archive(&out, "kernel-iface", &[kif_obj]);
    let mut objs = Vec::new();
    for rel in KERNEL_SRCS {
        let p = root.join(rel);
        println!("cargo:rerun-if-changed={}", p.display());
        let obj = out.join(format!("kernel-{}.o", p.file_stem().unwrap().to_string_lossy()));
        compile(&pas, &p, &obj);
        objs.push(obj);
    }
    archive(&out, "l2-kernel", &objs);
}

fn archive(out: &Path, lib: &str, objs: &[PathBuf]) {
    let name = lib.replace(['-', '.'], "_");
    let archive = out.join(format!("lib{name}.a"));
    let _ = std::fs::remove_file(&archive);
    let st = Command::new("ar").arg("rcs").arg(&archive).args(objs).status().unwrap();
    assert!(st.success(), "ar failed for {lib}");
    // Tests reference the symbols directly; the (empty) lib crate does not.
    println!("cargo:rustc-link-arg-tests={}", archive.display());
}

fn compile(pas: &str, src: &Path, obj: &Path) {
    let o = Command::new(pas).args(["build", "--emit", "elf64"]).arg(src).arg("-o").arg(obj).output().unwrap();
    assert!(o.status.success(), "paideia-as {}: {}", src.display(), String::from_utf8_lossy(&o.stderr));
}
