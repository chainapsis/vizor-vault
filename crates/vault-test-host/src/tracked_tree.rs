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
/// The files under `source` must be exactly the git-tracked ones. An untracked
/// or ignored file, or a tracked file missing from disk, stops the copy, so
/// generated fixtures never depend on local checkout state and never pick up
/// private files left beside the public ones.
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
    ensure!(
        found.len() == tracked.len(),
        "tracked fixture file is missing from the source: {}",
        tracked
            .iter()
            .find(|path| !found.contains(path))
            .map_or_else(String::new, |path| source.join(path).display().to_string())
    );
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
mod tests;
