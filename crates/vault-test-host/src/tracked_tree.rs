//! Copies fixture directories out of a source checkout using git-tracked files only.

use std::{
    collections::BTreeSet,
    fs,
    path::{Path, PathBuf},
    process::Command,
};

use anyhow::{Context, Result, bail, ensure};

/// Copies `source` into the absent `destination`.
///
/// Every regular file under `source` must be tracked by git. An untracked or
/// ignored file stops the copy, so generated fixtures never depend on local
/// checkout debris and never pick up private files left beside the public ones.
pub fn copy_tracked_tree(source: &Path, destination: &Path) -> Result<()> {
    ensure!(
        source.is_dir(),
        "missing fixture source: {}",
        source.display()
    );
    ensure!(
        !destination.exists(),
        "destination exists: {}",
        destination.display()
    );
    let tracked = tracked_files(source)?;
    let mut found = Vec::new();
    collect_files(source, Path::new(""), &mut found)?;
    for relative in &found {
        ensure!(
            tracked.contains(relative),
            "untracked file in fixture source: {}",
            source.join(relative).display()
        );
    }
    fs::create_dir_all(destination)?;
    for relative in &found {
        let target = destination.join(relative);
        fs::create_dir_all(target.parent().context("fixture target parent")?)?;
        fs::copy(source.join(relative), &target)?;
    }
    Ok(())
}

/// Paths of the git-tracked files under `directory`, relative to it.
fn tracked_files(directory: &Path) -> Result<BTreeSet<PathBuf>> {
    let output = Command::new("git")
        .arg("-C")
        .arg(directory)
        .args(["ls-files", "-z", "--cached", "--"])
        .output()
        .context("run git ls-files in the fixture source")?;
    ensure!(
        output.status.success(),
        "fixture source must be inside a git work tree: {}",
        directory.display()
    );
    let listed = String::from_utf8(output.stdout).context("git ls-files output")?;
    Ok(listed
        .split('\0')
        .filter(|path| !path.is_empty())
        .map(PathBuf::from)
        .collect())
}

fn collect_files(root: &Path, relative: &Path, out: &mut Vec<PathBuf>) -> Result<()> {
    let mut entries = fs::read_dir(root.join(relative))?.collect::<std::io::Result<Vec<_>>>()?;
    entries.sort_by_key(|entry| entry.file_name());
    for entry in entries {
        let path = relative.join(entry.file_name());
        let kind = entry.file_type()?;
        if kind.is_dir() {
            collect_files(root, &path, out)?;
        } else if kind.is_file() {
            out.push(path);
        } else {
            bail!("unsupported fixture entry: {}", root.join(&path).display());
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn git(directory: &Path, args: &[&str]) {
        let status = Command::new("git")
            .arg("-C")
            .arg(directory)
            .args(args)
            .status()
            .unwrap();
        assert!(status.success(), "git {args:?}");
    }

    fn repository_with_family() -> tempfile::TempDir {
        let temp = tempfile::tempdir().unwrap();
        let root = temp.path();
        git(root, &["init", "-q"]);
        fs::create_dir_all(root.join("family/nested")).unwrap();
        fs::write(root.join("family/a.json"), b"{}").unwrap();
        fs::write(root.join("family/nested/b.bin"), [1, 2, 3]).unwrap();
        git(root, &["add", "family"]);
        temp
    }

    #[test]
    fn copies_every_tracked_file() {
        let repository = repository_with_family();
        let destination = repository.path().join("copy");
        copy_tracked_tree(&repository.path().join("family"), &destination).unwrap();
        assert_eq!(fs::read(destination.join("a.json")).unwrap(), b"{}");
        assert_eq!(
            fs::read(destination.join("nested/b.bin")).unwrap(),
            [1, 2, 3]
        );
    }

    #[test]
    fn rejects_untracked_files_without_copying() {
        let repository = repository_with_family();
        fs::write(repository.path().join("family/nested/debris.txt"), b"x").unwrap();
        let destination = repository.path().join("copy");
        let error = copy_tracked_tree(&repository.path().join("family"), &destination)
            .unwrap_err()
            .to_string();
        assert!(
            error.contains("untracked file in fixture source"),
            "{error}"
        );
        assert!(!destination.exists());
    }

    #[test]
    fn rejects_a_source_outside_git() {
        let temp = tempfile::tempdir().unwrap();
        fs::create_dir(temp.path().join("family")).unwrap();
        fs::write(temp.path().join("family/a.json"), b"{}").unwrap();
        assert!(copy_tracked_tree(&temp.path().join("family"), &temp.path().join("copy")).is_err());
    }
}
