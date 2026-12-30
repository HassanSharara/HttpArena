fn main() {
    println!("cargo:rerun-if-changed=proto/benchmark.proto");
    prost_build::compile_protos(&["proto/benchmark.proto"], &["proto"]).unwrap();
}
