#[cfg(not(target_os = "android"))]
fn main() -> anyhow::Result<()> {
    huginn_mobile::run()
}
#[cfg(target_os = "android")]
fn main() {}
