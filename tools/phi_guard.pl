#!/usr/bin/env perl
# Lab core: identical in every lab repository; change it in
# vlmurthylab/project-template. Per-repository settings are in phi-guard.conf.
#
# Checks what is about to be committed (or everything in the repository) for
# subject-level data and things that look like PHI. Run by hooks/pre-commit
# and by the GitHub check in .github/workflows/phi-check.yml.
#
#   perl tools/phi_guard.pl --staged   files staged for the next commit
#   perl tools/phi_guard.pl --all      every file in the repository
#
# It refuses:
#   - data file types (CSV, Excel, .rds, .parquet, DICOM, ...), even if they
#     were force-added past .gitignore. Allowed: .csv/.tsv in reference/ and
#     results/tables/;
#   - compressed files, model weights, R Notebook (.nb.html) files, and
#     knitr/Quarto caches;
#   - anything in data/ (except data/README.md) or in a phi/ folder;
#   - secrets and files that reveal real paths: .env, .Renviron, .pgpass,
#     credentials, tokens, private keys (by name or by a -----BEGIN ... PRIVATE
#     KEY----- block in any file), salts, checksum manifests and path maps; files
#     matching BLOCK_FILES (this repository's own never-commit list);
#   - files larger than LARGE_FILE_MB;
#   - text that looks like PHI: SSNs, MRN-like numbers (7+ digits), phone
#     numbers and full dates (2024-03-05, 2024_03_05, 3/5/2024, 05.03.2024,
#     month names such as March 5, 2024 or 05MAR2024, and after an
#     underscore) everywhere, in code, notes and outputs alike, and in file
#     and folder names; email addresses in notes and outputs. A
#     date only an example needs is written as a placeholder, <YYYY-MM-DD>,
#     which never matches. Dates pass in preprint IDs, calendar versions of
#     packages, the registry's snapshot names (nclr_ or rdw_ then the date),
#     conda pins in environment*.yml, uv.lock upload times and its
#     exclude-newer line, a CITATION.cff date-released: line, the <updated>
#     line of a citation style or CSL locale file, license files (LICENSE,
#     LICENCE, COPYING at the top, or any file in a top-level LICENSES/
#     folder) and phi-guard.conf's ALLOW_FILES line, as described below and
#     in the README;
#   - counts below MIN_CELL in summary tables, if MIN_CELL is set;
#   - row-level data even when it has no identifiers (for example de-identified
#     cohort study data), in any file that is not code: long runs of rows that
#     look like a table (delimited or printed), long lists of records or values
#     (JSON, dput(), HTML tables, YAML), tables with a participant ID column
#     (ID_COLUMNS), and notebooks saved with outputs.
# Settings are in phi-guard.conf. The PHI patterns follow R/check_outputs.R in
# um-nuc-cardiology-registry.
#
# Escapes: a line containing the text phi-ok is skipped by the PHI patterns
# (put it in a comment).
#
# Provenance tokens (written by the lab's provkit library and the registry's
# umnc_cite()) carry machine dates and checksums in fixed forms, which would
# otherwise look like MRNs. Only these exact tokens are removed from a line
# before the PHI patterns run; everything else on the line, file names
# included, is still checked:
#   [nclr-extract:YYYYMMDD:<8 hex>]   a registry extract (always 32 characters)
#   [t:YYYYMMDD-HHMM]                 a time
#   [sha256:<64 hex>]                 a file checksum
# Dates must be real-looking (19xx or 20xx, month 01-12, day 01-31) and hex
# lower case; anything else is not a token and is checked as usual.
# A file named extract-version.txt (in any folder) must have one line per
# extract, each exactly "<extract token> <label>", with a label of 1 to 80
# characters and nothing else in the file; ALLOW_FILES does not exempt it.
#
# Lock files from uv (uv.lock) and pixi (pixi.lock) record each package
# download's size in bytes, and pixi its build time in milliseconds: long
# numbers that would otherwise look like MRNs; uv also records when each was
# uploaded to the package index, a full date. Only those values are blanked,
# only in a field of the exact form the tool writes (in uv.lock, the size in a
# { url = "https://....whl|.tar.gz|.zip", hash = "sha256:<64 hex>", size = N
# entry, and the upload-time = "<date>T<time>Z" right after it; in
# pixi.lock, a line that is exactly two spaces then "size: <digits>"
# or "timestamp: <13 digits>", inside a "- conda: https://..." or
# "- pypi: https://..." package entry), and only when the file's name is exactly
# uv.lock or pixi.lock and its first line is the one that tool writes
# ("version = N" or "version: N"). Everything else in the file, including the
# rest of each of those lines, is still checked. A file with one of those names
# that starts any other way gets every check; one that does start that way but
# isn't a real lock file can still slip numbers through in those exact fields,
# so read lock files in review like any other file.
#
# renv.lock records each package's DESCRIPTION fields: its title and
# description, its authors and maintainer (with email addresses), its
# release date and web addresses, which trip the PHI patterns. In a file
# named exactly renv.lock whose first two lines are the ones renv writes
# ("{" then '  "R": {'), two kinds of value are blanked:
#   - each package's text: a line inside the "Packages" section that is
#     exactly six spaces, "<key>": "<text>" and an optional comma. Not
#     blanked, so still checked: "RemoteUrl" (the folder a local package was
#     installed from), and any value that is a path or local source
#     ("local::...", "file:...", "/...", "~...", "C:\...", "\\server\...").
#   - a package repository's web address in renv's header, before "Packages":
#     a line that is exactly eight spaces, "URL": "https://..." with no "@" in
#     it (which may be a dated snapshot).
# The keys and every other line (the rest of renv's header, arrays such as
# "Requirements") are still checked, and renv.lock gets the record counts
# like any other file.
#
# Files matching ALLOW_FILES (for example a large published reference
# table) skip the file-type, PHI and row-level checks; they never override
# the never-commit lists above.
#
# Uses only Perl's standard library: Perl comes with Git for Windows and macOS.

use strict;
use warnings;
use Encode ();

my $mode = shift // '';
die "usage: perl tools/phi_guard.pl --staged | --all\n"
  unless $mode eq '--staged' || $mode eq '--all';

chomp(my $root = `git rev-parse --show-toplevel`);
die "phi_guard: not inside a git repository\n" if $? != 0;
chdir $root or die "phi_guard: cannot enter $root\n";

# ---- Settings ----
my %conf = (MIN_CELL => 0, COUNT_COLUMNS => 'n,count', LARGE_FILE_MB => 10, ALLOW_FILES => '', BLOCK_FILES => '',
            MAX_TABLE_ROWS => 200,
            ID_COLUMNS => 'id,idno,id_c,short_id,pid,iid,fid,seqn,eid,shareid,mrn,subjid,subject_id,subjectid,'
                        . 'participant_id,patient_id,person_id,sample_id,study_id,record_id,dbgap_subject_id');
if (open my $fh, '<', 'phi-guard.conf') {
  while (<$fh>) {
    s/\r?\n$//;
    next if /^\s*(#|$)/;
    $conf{$1} = $2 if /^\s*(\w+)\s*=\s*(.*?)\s*$/;
  }
}
for my $k (qw(MIN_CELL LARGE_FILE_MB MAX_TABLE_ROWS)) {
  die "phi_guard: $k in phi-guard.conf must be a whole number\n" unless $conf{$k} =~ /^\d+$/;
}
my %count_col = map { lc($_) => 1 } grep { length } split /\s*,\s*/, $conf{COUNT_COLUMNS};
my %id_col    = map { lc($_) => 1 } grep { length } split /\s*,\s*/, $conf{ID_COLUMNS};

# File patterns (ALLOW_FILES, BLOCK_FILES, the lists below) work like
# .gitignore: * matches within a folder, **/ any number of folders (including
# none), ? one character; a trailing / means a folder and everything in it; a
# pattern with no / except a trailing one matches that name in any folder; a
# leading / anchors it to the top of the repository.
# ALLOW_FILES: an exact path (a full path from the top, with no wildcards or
# trailing /) skips the file-type, PHI and row-level checks; a folder, a glob
# or a bare name skips only the PHI and row-level checks, so data file types,
# compressed files, model weights and caches are still refused. Neither overrides data/,
# phi/, .env, the never-commit lists or the size limit.
sub glob_re {
  my ($g, $nocase) = @_;
  my $anchored = $g =~ s{^/}{};
  my $dir = $g =~ s{/$}{};
  my $re = join '', map {
    $_ eq '**/' ? '(?:.*/)?' : $_ eq '**' ? '.*' : $_ eq '*' ? '[^/]*' : $_ eq '?' ? '[^/]' : quotemeta
  } split m{(\*\*/|\*\*|\*|\?)}, $g;
  $re .= '/.*' if $dir;
  $re = ($anchored || $g =~ m{/}) ? "^$re\$" : "(?:^|/)$re\$";
  return $nocase ? qr/$re/i : qr/$re/;
}
my @allow_items = grep { length } split /\s*,\s*/, $conf{ALLOW_FILES};
my %allow_exact = map { s{^/}{}r => 1 } grep { m{/.} && !m{[*?]|/$} } @allow_items;
my @allow_re = map { glob_re($_) } grep { !(m{/.} && !m{[*?]|/$}) } @allow_items;
sub allowed { my ($f) = @_; return 2 if $allow_exact{$f}; for (@allow_re) { return 1 if $f =~ $_ } 0 }

# Never committed, in any lab repository: secrets, and files that list real
# paths (which can hold names and MRNs). BLOCK_FILES adds this repository's own
# (paths, folders ending in /, or globs; a name without / matches anywhere).
# ALLOW_FILES cannot override either list.
# Names are matched in any folder and in any letter case. Kept narrow (by
# extension) so code and docs about these things, like R/secrets.R, are not
# caught: ALLOW_FILES cannot release a file from this list.
my @core_block = map { glob_re($_, 1) } (
  '.Renviron', '.pgpass', '.netrc', '.httr-oauth', '.git-credentials', '.aws/', '.ssh/', 'secrets/', 'credentials/',
  'id_rsa*', 'id_ecdsa*', 'id_ed25519*', '*.pem', '*.p12', '*.pfx', '*.ppk', '*.keystore', '*.jks', 'client_secret*.json',
  (map { ("credentials.$_", "secrets.$_") } qw(json csv txt ini cfg yml yaml toml env)), 'credentials', 'secrets',
  'salt', '*.salt', 'SHA256SUMS', 'SHA256SUMS*.txt', '*.md5', '*.sha256', 'upstream-checksums', 'upstream-checksums*.txt',
  'STAT.baseline', (map { "pathmap*.$_" } qw(tsv csv txt)));
# Matched without regard to case, like the list above: exports from Windows
# often have upper-case extensions (A.XML). ALLOW_FILES stays exact.
my @repo_block = map { glob_re($_, 1) } grep { length } split /\s*,\s*/, $conf{BLOCK_FILES};

# ---- Rules ----
my $DATA_EXT = qr/\.(csv|tsv|xlsx?|xlsm|ods|parquet|feather|arrow|fst|sav|dta|sas7bdat|xpt|sqlite3?|db|duckdb
                    |rds|rda|rdata|rdb|rdx|qs|pkl|pickle|npy|npz|h5|hdf5|mat|dcm|nii|edf|hea|dat|dump|backup)$/xi;
# Model weights: models trained on protected data can memorize it, and data use
# agreements often cover derived models. Weights the agreements allow to be
# released go to a model hub (the lab's Hugging Face organization), not git.
my $WEIGHTS  = qr/\.(pt|pth|ckpt|safetensors|onnx|joblib|keras|tflite|gguf|bin|pb|msgpack|mlmodel|params|pdparams)$/i;
my $PACKED   = qr/\.(zip|gz|tgz|bz2|xz|zst|7z|rar|tar)$/i;   # can hide anything
my $CODE_EXT = qr/\.(r|py|sql|sh|ps1|bat|jl|m|js|ts|c|cc|cpp|h|java|go|rs|pl|pm|do|sas|sbatch|slurm|yml|yaml|toml)$/i;
my $ROW_SKIP = qr/\.(r|py|sql|sh|ps1|bat|jl|m|js|ts|c|cc|cpp|h|java|go|rs|pl|pm|do|sas|sbatch|slurm|svg|eps|ps)$/i;  # hand-written code; vector figures
# Lock files of the lab's Python package tools (uv, pixi), by exact name
# (letter case included), that start the way the tool writes them ("version =
# N" or "version: N"): lists of software packages whose many '}, {' or
# '- key:' entries look like data records. Every downloaded package in a real
# uv.lock or pixi.lock carries a checksum, so such a file skips the JSON and
# YAML record counts below only when it has at least one line holding a
# package checksum for every two records. A package checksum is a line in
# exactly the form one of these tools writes (either form counts in either
# file): uv's '{ ..., hash = "sha256:<hex>"' entry (after "{" or ","), uv's
# 'source = { git = "...#<commit>"' line for a git dependency, or pixi's
# line that is only "sha256: <hex>" or "md5: <hex>". A hash anywhere else
# doesn't count, whatever its key ("pid_hash", "mrn.sha256") and whatever its
# form (bare hex, "sha256:<hex>", a provenance token), so data saved under a
# lock file's name gets every check. renv.lock needs no record-count
# allowance (it lists packages by name, which never looks like records), and
# other tools' lock files (npm, composer, poetry and the like) get every
# check; a project that needs one asks Venk to list it in ALLOW_FILES.
# Lock files are still read in review like any other file.
my $PKG_CHECKSUM = qr{(?m:^)[ \t]*(?:sha256:[ ][0-9a-f]{64}|md5:[ ][0-9a-f]{32})[ \t]*\r?(?m:$)
                     |[\{,][ \t]*hash[ ]=[ ]"sha256:[0-9a-f]{64}"
                     |source[ ]=[ ]\{[ ]git[ ]=[ ]"[^"\n]*\#[0-9a-f]{40}"}x;
# Lock files whose package sizes and build times are blanked before the PHI
# patterns (see the top of this file): by exact name, the first line the tool
# writes, and the field holding the number (the part before the number is $1).
my %LOCK_NUMBERS = (
  # uv: the size of a downloaded wheel or source archive, and the time it was
  # uploaded to the package index, if uv wrote one (upload-time = "<ISO date>
  # T<time>Z", uv 0.7 and later). uv before 0.7 ends the entry right after the
  # size ("size = N }"); later versions add a comma.
  'uv.lock'   => [qr/^version = \d+$/,
                  qr/(\{ url = "https:\/\/[^"\s]+\.(?:whl|tar\.gz|zip)", hash = "sha256:[0-9a-f]{64}", size = )\d+(?:, upload-time = "(?:19|20)\d\d-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d{1,9})?Z")?(?=,| \})/],
  # pixi: a package's size, or its build time in milliseconds (13 digits),
  # each on its own line indented by exactly two spaces, inside a package
  # entry (the lines under "- conda: https://..." or "- pypi: https://...").
  'pixi.lock' => [qr/^version: \d+$/,  qr/^(  (?:size: (?=\d+$)|timestamp: (?=\d{13}$)))\d+$/,
                  qr/^- (?:conda|pypi): https:\/\/\S+$/],
);
my $NOTE_EXT = qr/\.(md|markdown|rmd|qmd|rst|tex|bib|cff)$/i;   # notes and documents you write
my $SKIP_EXT = qr/\.(png|jpe?g|gif|tiff?|bmp|ico|pdf|woff2?|ttf|otf|eot)$/i;

# Month names and days for the month-name date pattern.
my $MONTH = qr/(?:jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)(?![a-z])/i;
my $DAY = qr/(?:0?[1-9]|[12]\d|3[01])(?:st|nd|rd|th)?/i;
# Numeric months and days, for dates written in digits.
my $MM = qr/(?:0?[1-9]|1[0-2])/;
my $DD = qr/(?:0?[1-9]|[12]\d|3[01])/;

my %PATTERNS = (
  'an SSN'             => qr/\b\d{3}-\d{2}-\d{4}\b/,
  # 7+ digits not part of a longer word or number: an underscore, a comma
  # (a CSV or JSON field) or a file extension doesn't protect them
  # (export_1234567.csv, 1234567,45), nor does a zero fraction (1234567.0,
  # an ID read as a number). Letters or digits next to them (hashes), a dot
  # before them (decimals like .1234567, DOIs like journal.pone.0234567) and
  # a non-zero fraction (1234567.25) do. Thousands commas never leave 7
  # digits in a row. Also caught:
  #   - 7+ digits after the letters MRN, in any case and anywhere, with any
  #     separator (MRN1234567, patientMRN_1234567, MRN.1234567 as R's
  #     make.names() writes "MRN 1234567");
  #   - an MRN in hyphenated groups (two of 3 or 4 digits, then optionally
  #     one of 2 to 4) after MRN as a word
  #     (MRN 123-456-789, MRN-123-456-789); groups split by spaces aren't,
  #     since summary lines such as "n_mrn 1520 1498" would be flagged. A
  #     year range after MRN ("MRN 2019-2023") is flagged too: mark that
  #     line phi-ok;
  #   - X and 7+ digits on their own (X1234567), as R's make.names() and
  #     read.csv() name a column made from an ID.
  # Deliberately let through, to keep DOIs and decimals passing: digits after
  # a dot (labs.1234567.csv) or before a non-zero fraction (1234567.1, as
  # make.unique() writes a repeated ID), and other letter prefixes (pt1234567).
  'an MRN-like number' => qr/(?<![A-Za-z0-9.])\d{7,}(?![A-Za-z0-9])(?!\.0*[1-9])|[Mm][Rr][Nn][\s_.:#=-]*\d{7,}|(?<![A-Za-z0-9_])[Mm][Rr][Nn][\s:#=_.-]*\d{3,4}-\d{3,4}(?:-\d{2,4})?(?![\d-])|(?<![A-Za-z0-9])[Xx]\d{7,}(?![A-Za-z0-9])/,
  'a phone number'     => qr/\(?\b\d{3}\)?[-. ]\d{3}[-. ]\d{4}\b/,
  'an email address'   => qr/[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}/,
  # Dates, in three shapes. Each is bounded by letters and digits, not by \b,
  # which treats _ as part of a word and so let labs_<date>.csv pass. A date
  # run straight onto a letter or digit (dob<date>) still passes, except an
  # ISO time: <date>T14:30 is caught.
  # Year first: 2024-03-05, 2024_03_05, 2024/03/05, 2024-3-5, 20240305T1430
  # (a compact ISO time; 8 digits alone are an MRN-like number), 2024.03.05 (with
  # dots, two digits each, so version numbers such as 2023.7.22 pass).
  'a full date (year first)' => qr{(?<![A-Za-z0-9])(?:19|20)\d{2}(?:([-_/])(?:0?[1-9]|1[0-2])\g{-1}(?:0?[1-9]|[12]\d|3[01])|\.(?:0[1-9]|1[0-2])\.(?:0[1-9]|[12]\d|3[01]))(?:(?![A-Za-z0-9])|(?=T\d))|(?<![A-Za-z0-9])(?:19|20)\d\d(?:0[1-9]|1[0-2])(?:0[1-9]|[12]\d|3[01])(?=T\d)},
  # Year last, month or day first (one of the two must be 12 or less, so
  # splits such as 20/20/60 pass): 3/5/2024, 3/5/24, 25/12/2024 (day first
  # with a four-digit year only, so 20/10/70 passes), 03-05-2024, 05.03.2024
  # (with - or ., a four-digit year only; also after a word and a hyphen,
  # scan-03-05-2024, but not after a number, so 1.03.05.2024 passes).
  'a full date (year last)'  => qr{(?<![A-Za-z0-9])(?:$MM/$DD/(?:19|20)?\d{2}|$DD/$MM/(?:19|20)\d{2})(?![A-Za-z0-9])|(?<![A-Za-z0-9])(?<![0-9][.-])(?:$MM-$DD|$DD-$MM)-(?:19|20)\d{2}(?![A-Za-z0-9])|(?<![A-Za-z0-9])(?<![0-9][.-])(?:$MM\.$DD|$DD\.$MM)\.(?:19|20)\d{2}(?![A-Za-z0-9])},
  # Month names, any letter case and order: March 5, 2024; March 5 , 2024;
  # Mar-05-2024; 5 March 2024; 5th of March 2024; 5-Mar-2024; 5-Mar-24
  # (Excel); 05MAR2024 and 05MAR24 (SAS date9 and date7); 05/Mar/2024 (web
  # server logs); March 5, '24; 2024 Mar 05 and 2024Mar05 (year first, the
  # month capitalized, so "in 2020 may 3 patients" passes); _ between the
  # parts (visit_Mar_05_2024); a time between day and year (Tue Mar 5
  # 14:00:00 2024, as ctime, R's date() and git log print). A month and year
  # alone passes.
  'a full date (month name)' => qr{(?<![A-Za-z])$MONTH\.?(?:\s+|[-/._])$DAY(?:\s*,\s*|\s+|[-/._]\s*)(?:(?:19|20)\d{2}(?![0-9])|'\d{2}(?![0-9]))|(?<![A-Za-z0-9.])$DAY(?:\s+of)?(?:\s+|[-/._])?$MONTH\.?(?:\s*,\s*|\s+|[-/._]\s*)?(?:19|20)\d{2}(?![0-9])|(?<![A-Za-z0-9.])$DAY\s+$MONTH\.?\s+'\d{2}(?![0-9])|(?<![A-Za-z0-9.])(?:0?[1-9]|[12]\d|3[01])([-/]?)$MONTH\g{-1}\d{2}(?![A-Za-z0-9])|(?<![A-Za-z0-9])(?:19|20)\d{2}(?:\s+|[-/._])?(?-i:(?=[A-Z]))$MONTH\.?(?:\s+|[-/._])?$DAY(?![A-Za-z0-9])|(?<![A-Za-z])$MONTH\s+$DAY\s+\d{1,2}:\d\d(?::\d\d)?\s+(?:[A-Za-z]{3,4}\s+)?(?:19|20)\d{2}(?![0-9])}i,
);
# Provenance tokens (see the top of this file). Removed before the PHI
# patterns run, so only their own digits are let through.
my $TOKEN_DATE = qr/(?:19|20)\d\d(?:0[1-9]|1[0-2])(?:0[1-9]|[12]\d|3[01])/;
my $EXTRACT_TOKEN = qr/\[nclr-extract:$TOKEN_DATE:[0-9a-f]{8}\]/;
my $TOKEN = qr/$EXTRACT_TOKEN|\[t:$TOKEN_DATE-(?:[01]\d|2[0-3])[0-5]\d\]|\[sha256:[0-9a-f]{64}\]/;
my $EXTRACT_LINE = qr/^$EXTRACT_TOKEN [^\s](?:[^\t]{0,78}[^\s])?$/;
# The registry's snapshot and extract names carry the database pull date:
# nclr_YYYY-MM-DD and rdw_YYYY-MM-DD, each optionally followed by .<n>. Only
# the date in exactly that form is removed (with nothing but a dot and
# digits, or a character other than a letter or digit, after it), also where
# a report's name carries the extract's (study_class_review_nclr_<date>.1.csv).
# bioRxiv and medRxiv IDs carry the posting date, dotted, then a number of
# 6 to 8 digits and maybe a version: YYYY.MM.DD.<digits>[v<n>], alone in a
# citation (medRxiv 2024;YYYY.MM.DD.<digits>) or in a DOI (10.1101/...). Only
# a date in exactly that form is let through.
my $PREPRINT_ID = qr{(?<![A-Za-z0-9.])(?:19|20)\d\d\.(?:0[1-9]|1[0-2])\.(?:0[1-9]|[12]\d|3[01])(?=\.\d{6,8}(?:v\d+)?(?![A-Za-z0-9_]))};
# Calendar versions (certifi 2023.11.17, ca-certificates 2024.03.11) look like
# dotted dates. One passes only as a version: after version = or version: (as
# lock files and package metadata write it), in a pip requirement (a package
# name with no space before == ~= >= <= !=, at the start of a line or after a
# quote, [ or comma, as requirements files and pyproject.toml write it, so
# "dob >= <date>" in code is still flagged), as "- name=<version>" in a conda
# environment*.yml, or in a package file's download URL: a wheel
# (.../certifi-2023.11.17-py3-none-any.whl), a conda package with its build
# string (.../ca-certificates-2024.03.11-h06a4308_0.conda), or a source
# archive on PyPI (files.pythonhosted.org/.../certifi-2023.11.17.tar.gz).
my $DOTTED = qr/(?:19|20)\d\d\.(?:0[1-9]|1[0-2])\.(?:0[1-9]|[12]\d|3[01])/;
my $VERSION_DATE = qr{(?:(?<![A-Za-z_])(?i:version)"?\s*[=:]\s*["']?|(?:^\s*|["'\[,]\s*)[A-Za-z0-9][A-Za-z0-9_.-]*(?:\[[^\]]*\])?(?:==|~=|>=|<=|!=)\s*)\K$DOTTED(?![A-Za-z0-9])|https?://[^\s"']*/[A-Za-z0-9_.]+(?:-[A-Za-z_][A-Za-z0-9_.]*)*-\K$DOTTED(?=-[A-Za-z0-9_.]+-[A-Za-z0-9_.]+-[A-Za-z0-9_.]+\.whl(?![A-Za-z0-9])|-[A-Za-z0-9_]+\.(?:conda|tar\.bz2)(?![A-Za-z0-9]))|https?://(?:files\.pythonhosted\.org|pypi\.org)/[^\s"']*/[A-Za-z0-9_.-]+-\K$DOTTED(?=\.tar\.gz(?![A-Za-z0-9]))};
my $CONDA_PIN = qr{^\s*-\s+[A-Za-z0-9_.-]+=\K$DOTTED(?![A-Za-z0-9])};   # in environment*.yml only
my $SNAPSHOT_NAME = qr/(?<![A-Za-z0-9])(nclr|rdw)_(?:19|20)\d\d-(?:0[1-9]|1[0-2])-(?:0[1-9]|[12]\d|3[01])(?=\.\d+(?![A-Za-z0-9])|[^A-Za-z0-9.]|\.(?!\d)|$)/;

# Full dates are checked in every file: a date pasted into a README, a worked
# example or a code comment can be a date of service as easily as one in an
# output. Email addresses are left out of code, which names its authors.
my @CODE_PATTERNS = ('an SSN', 'an MRN-like number', 'a phone number', 'a full date (year first)', 'a full date (year last)',
                     'a full date (month name)');
my @NOTE_PATTERNS = (@CODE_PATTERNS, 'an email address');
my @ALL_PATTERNS  = @NOTE_PATTERNS;

# ---- Files to check ----
my @files;
{
  local $/ = "\0";
  my @cmd = $mode eq '--staged' ? qw(git diff --cached --name-only --diff-filter=ACMR -z) : qw(git ls-files -z);
  open my $g, '-|', @cmd or die;
  @files = map { chomp; $_ } <$g>;
}

sub content {           # the version being committed, or the file on disk
  my ($f) = @_;
  my $c;
  if ($mode eq '--staged') {
    open my $g, '-|', 'git', 'show', ":$f" or return '';
    binmode $g; local $/; $c = <$g>;
  } else {
    open my $fh, '<', $f or return '';
    binmode $fh; local $/; $c = <$fh>;
  }
  $c //= '';
  # UTF-16 text (Excel "Unicode Text", Windows PowerShell redirection) would
  # otherwise look binary and skip every check.
  if    ($c =~ /^\xFF\xFE/) { $c = Encode::encode('UTF-8', Encode::decode('UTF-16LE', substr($c, 2))) }
  elsif ($c =~ /^\xFE\xFF/) { $c = Encode::encode('UTF-8', Encode::decode('UTF-16BE', substr($c, 2))) }
  $c =~ s/^\xEF\xBB\xBF//;   # UTF-8 byte-order mark (Excel "CSV UTF-8")
  return $c;
}

sub size_bytes {
  my ($f) = @_;
  if ($mode eq '--staged') { chomp(my $s = `git cat-file -s ":$f"`); return $s || 0 }
  return -s $f // 0;
}

my $N = $conf{MAX_TABLE_ROWS};
my $MAX_HITS = 50;   # lines listed for each PHI pattern in a file; the rest are counted
my @problems;

for my $f (@files) {
  next if $f =~ m{^(hooks/|tools/phi_guard\.pl$)};
  my $ok = allowed($f);

  # File types and places that never belong in git.
  if ($f =~ m{^data/} && $f ne 'data/README.md') { push @problems, "$f: files in data/ are never committed"; next }
  if ($f =~ m{(^|/)phi/})                       { push @problems, "$f: files in a phi/ folder are never committed"; next }
  if ($f =~ m{(^|/)\.env(\.|$)})                { push @problems, "$f: .env files hold local settings and secrets"; next }
  if (grep { $f =~ $_ } @core_block) { push @problems, "$f: secrets, checksum manifests and path maps are never committed"; next }
  if (grep { $f =~ $_ } @repo_block) { push @problems, "$f: on this repository's never-commit list (BLOCK_FILES in phi-guard.conf)"; next }
  unless ($ok == 2) {
    my $allowed_table = $f =~ m{^(reference|results/tables)/.*\.(csv|tsv)$}i;
    if ($f =~ $DATA_EXT && !$allowed_table) {
      push @problems, "$f: data file type (only .csv/.tsv in reference/ and results/tables/ are allowed)"; next;
    }
    if ($f =~ $PACKED) { push @problems, "$f: compressed file; it can hold data the check cannot see"; next }
    if ($f =~ $WEIGHTS) { push @problems, "$f: model weights; they stay on lab storage, and models the data use agreement allows to be released go on the lab's Hugging Face, not in git"; next }
    if ($f =~ /\.nb\.html$/i || $f =~ m{(^|/)(_freeze|[^/]*_cache)/}) {
      push @problems, "$f: R Notebook, knitr cache or Quarto freeze file; these store results computed from the data"; next;
    }
  }
  # The file's name and folders get the PHI patterns too (a file named for a
  # patient's ID or scan date), unless ALLOW_FILES lists it. Provenance tokens
  # and the registry's snapshot names are let through as in the text below.
  unless ($ok) {
    my $name = $f =~ s/$TOKEN/[token]/gr =~ s/$SNAPSHOT_NAME/$1_[date]/gr;
    # Not email addresses: image names such as logo@2x.png look like one.
    for my $p (grep { $_ ne 'an email address' } @ALL_PATTERNS) {
      push @problems, "$f: the file's name looks like $p (rename it, or ask Venk to list it in ALLOW_FILES)" if $name =~ $PATTERNS{$p};
    }
  }
  my $mb = size_bytes($f) / 1048576;
  if ($conf{LARGE_FILE_MB} > 0 && $mb > $conf{LARGE_FILE_MB}) {
    push @problems, sprintf("%s: %.1f MB is over LARGE_FILE_MB (%s); large files usually hold data", $f, $mb, $conf{LARGE_FILE_MB});
    next;
  }

  my $text = $f =~ $SKIP_EXT ? '' : content($f);
  # A private key is refused whatever the file is called (and ALLOW_FILES
  # cannot release it). Placeholder blocks in docs, with no key body, pass.
  if ($text =~ /-----BEGIN (?:[A-Z]+ )*PRIVATE KEY-----\s*[A-Za-z0-9+\/=]{20,}/) {
    push @problems, "$f: contains a private key; keys are never committed"; next;
  }
  # extract-version.txt names the registry extracts a paper used, and nothing
  # else: every line must be exactly a token and a short label.
  if ($f =~ m{(?:^|/)extract-version\.txt$}i) {
    my @el = split /\r\n?|\n/, $text;
    my ($bad) = grep { $el[$_] !~ $EXTRACT_LINE } 0 .. $#el;
    if (!@el) { push @problems, "$f: extract-version.txt is empty; it needs one line per extract used" }
    elsif (defined $bad) {
      push @problems, sprintf("%s:%d: each line of extract-version.txt must be exactly an extract token and a short label, like [nclr-extract:YYYYMMDD:1a2b3c4d] main cohort", $f, $bad + 1);
    }
  }
  next if $f =~ $SKIP_EXT || $ok;
  next if substr($text, 0, 8000) =~ /\0/;      # binary
  # Embedded images and fonts (base64 data URIs) cannot hold readable data but
  # look like digit runs; in HTML, scripts and styles (jQuery, Bootstrap) look
  # like data too. Drop them, but keep JSON data blocks (htmlwidgets, plotly),
  # which can hold real data.
  $text =~ s{data:[\w/+.-]+;base64,[A-Za-z0-9+/=]+}{data:}g;
  if ($f =~ /\.html?$/i) {
    $text =~ s{<script\b(?![^>]*application/json)[^>]*>.*?</script>}{}gis;
    $text =~ s{<style\b[^>]*>.*?</style>}{}gis;
  }
  my @lines = split /\r\n?|\n/, $text;          # Windows, old Mac and Unix line endings
  # A uv or pixi lock file, if it really is one: the field whose number to blank.
  my ($lock_name) = $f =~ m{(?:^|/)(uv\.lock|pixi\.lock)$};
  my $lock_field = $lock_name && @lines && $lines[0] =~ $LOCK_NUMBERS{$lock_name}[0]
                 ? $LOCK_NUMBERS{$lock_name}[1] : undef;
  # For pixi, the line that opens a package entry; the entry runs until the
  # next line that isn't indented.
  my $lock_entry = $lock_field ? $LOCK_NUMBERS{$lock_name}[2] : undef;
  my $in_entry = 0;
  # A renv.lock, if it really is one (named exactly renv.lock, starting the way
  # renv writes it): each package's text values are blanked (see the top of
  # this file).
  my $renv = $f =~ m{(?:^|/)renv\.lock$} && @lines >= 2 && $lines[0] eq '{' && $lines[1] eq '  "R": {';
  my ($in_packages, $past_packages) = (0, 0);

  # PHI-looking text: every line that matches a pattern (up to $MAX_HITS
  # lines of each pattern in a file, then a count of the rest), so one pass
  # shows everything to fix. Every file
  # gets every pattern, except email addresses in code.
  my @pats = $f =~ $CODE_EXT ? @CODE_PATTERNS : $f =~ $NOTE_EXT ? @NOTE_PATTERNS : @ALL_PATTERNS;
  # A license file (LICENSE, LICENCE or COPYING, optionally .md or .txt, at
  # the top of the repository or in a top-level LICENSES/ folder) is
  # published text whose dates are the license's own (the GPL's "29 June
  # 2007"): the date patterns skip it; every other check still applies.
  @pats = grep { !/full date/ } @pats if $f =~ m{^(?:LICENSES/[^/]+|(?:LICEN[CS]E|COPYING)(?:\.(?:md|txt))?)$};
  my $cff = $f =~ m{(?:^|/)CITATION\.cff$};
  my $conda_env = $f =~ m{(?:^|/)environment[^/]*\.ya?ml$};
  my $csl = $f =~ m{(?:\.csl|(?:^|/)locales-[A-Za-z-]+\.xml)$};
  my %seen;
  for my $i (0 .. $#lines) {
    # Provenance tokens, snapshot names and calendar versions only (preprint
    # IDs and lock-file fields below).
    my $line = $lines[$i] =~ s/$TOKEN/[token]/gr =~ s/$SNAPSHOT_NAME/$1_[date]/gr =~ s/$VERSION_DATE/[version]/gr;
    $line =~ s/$CONDA_PIN/[version]/ if $conda_env;
    # uv.lock's exclude-newer setting (uv lock --exclude-newer): a cutoff for
    # package releases, on its own line exactly as uv writes it.
    $line =~ s/^(exclude-newer = ")(?:19|20)\d\d-(?:0[1-9]|1[0-2])-(?:0[1-9]|[12]\d|3[01])T\d\d:\d\d:\d\d(?:\.\d+)?Z(")$/$1\[date]$2/ if $lock_field && $lock_name eq 'uv.lock';
    # A preprint ID's date: with an 8-digit number (bioRxiv and medRxiv's
    # current form), anywhere; with 6 or 7 digits, which could be a time of
    # day, only in a 10.1101/ DOI or on a line naming bioRxiv or medRxiv.
    if ($line =~ /biorxiv|medrxiv/i) { $line =~ s/$PREPRINT_ID/[date]/g }
    else { $line =~ s/(?<=10\.1101\/)$PREPRINT_ID/[date]/g; $line =~ s/$PREPRINT_ID(?=\.\d{8}(?:v\d+)?(?![A-Za-z0-9_]))/[date]/g }
    $in_entry = $line =~ $lock_entry ? 1 : $line =~ /^\S/ ? 0 : $in_entry if $lock_entry;
    $line =~ s/$lock_field/${1}[n]/g if $lock_field && (!$lock_entry || $in_entry);   # lock-file sizes and build times only
    if ($renv) {                                    # renv.lock: package text values only
      $past_packages ||= $in_packages && $line =~ /^  \S/;
      $in_packages = $line eq '  "Packages": {' ? 1 : $line =~ /^  \S/ ? 0 : $in_packages;
      # Every text value but RemoteUrl, the folder a local package was
      # installed from, which is checked like any path.
      # A value that is a path or a local source ("local::...", "file:...",
      # "/...", "~...", "C:\..." or a network share "\\server\...") is checked
      # too, whatever its key.
      $line =~ s/^(      "(?!RemoteUrl")[^"\\]+": )"(?!local::|file:|[\/~]|[A-Za-z]:[\\\/]|\\\\)(?:[^"\\]|\\.)*"(,?)$/$1"[text]"$2/ if $in_packages;
      # A package repository's web address in renv's header, which may be a
      # dated snapshot such as https://packagemanager.posit.co/cran/2024-06-01
      # (one with "@" in it, which could hold a login, is checked).
      $line =~ s{^(        "URL": )"https://[^"\s@]*"(,?)$}{$1"[url]"$2} if !$in_packages && !$past_packages;
    }
    # CITATION.cff: the release date, a line of exactly date-released: and an
    # ISO date (quoted or not), which the citation format requires.
    $line =~ s/^(date-released:[ \t]*)(["']?)(?:19|20)\d\d-(?:0[1-9]|1[0-2])-(?:0[1-9]|[12]\d|3[01])\2[ \t]*$/$1\[date]/ if $cff;
    # A citation style (.csl) or CSL locale file (locales-xx-XX.xml): its
    # last-updated time, a line of exactly <updated>, an ISO date and time,
    # and </updated>, which the CSL format requires.
    $line =~ s/^(\s*<updated>)(?:19|20)\d\d-(?:0[1-9]|1[0-2])-(?:0[1-9]|[12]\d|3[01])T\d\d:\d\d:\d\d(?:\.\d+)?(?:Z|[+-]\d\d:\d\d)?(<\/updated>\s*)$/$1\[date]$2/ if $csl;
    next if $line =~ /phi-ok/;
    next if $line =~ m{"image/(png|jpeg|gif|svg\+xml)"};   # notebook plot data
    # phi-guard.conf's ALLOW_FILES line (the one in effect) names files Venk
    # has exempted, whose names may hold a date (ecg-databases' dated review
    # workbooks): the date patterns skip it; the others still apply.
    my $allow_line = $f eq 'phi-guard.conf' && $line =~ /^\s*ALLOW_FILES\s*=\s*(.*?)\s*$/ && $1 eq $conf{ALLOW_FILES};
    for my $p (@pats) {
      next if $allow_line && $p =~ /full date/;
      next unless $line =~ $PATTERNS{$p};
      push @problems, sprintf("%s:%d: looks like %s", $f, $i + 1, $p) if ++$seen{$p} <= $MAX_HITS;
    }
  }
  for my $p (@pats) {
    push @problems, sprintf("%s: %d more lines look like %s", $f, $seen{$p} - $MAX_HITS, $p) if ($seen{$p} // 0) > $MAX_HITS;
  }

  # Row-level data, which may carry no identifiers at all (de-identified cohort
  # data is IDs and measurements). Hand-written code and vector figures are skipped.
  unless ($f =~ $ROW_SKIP) {
    my @found;

    # Notebooks must be committed with outputs cleared.
    push @found, "$f: notebook saved with outputs; clear them before committing (for example with nbstripout)"
      if $f =~ /\.ipynb$/i && $text =~ /"outputs"\s*:\s*\[\s*[^\]\s]/;

    my ($rtext, @rlines) = ($text, @lines);

    if ($N > 0) {
      # Long runs of lines that look like rows of one table: the same number of
      # delimiters (quoted fields removed first, so "HTN, DM" doesn't break the
      # run; a single delimiter counts only if a field is a number, so two-column
      # tables are caught but prose and .bib entries are not), or lines that are
      # mostly numbers (printed data frames, .Rout and .log output, fixed-width
      # text), whose word counts may vary.
      my (%run, %prev);   # shape => [run length, first line of run]
      my ($best, $best_at, $best_kind) = (0, 0, '');
      my $num = qr/^\s*[-+]?(?:\d[\d.,]*|\.\d+)(?:[eE][-+]?\d+)?%?\s*$/;
      for my $i (0 .. $#rlines) {
        last if $best > $N;
        my $l = $rlines[$i] =~ s/"(?:[^"\\]|""|\\.)*"/Q/gr;
        my %shape;
        my %k = (',' => ($l =~ tr/,//), "\t" => ($l =~ tr/\t//), '|' => ($l =~ tr/|//), ';' => ($l =~ tr/;//));
        for my $d (',', "\t", '|', ';') {
          my $k = $k{$d};
          $shape{$d} = $k if $k >= 2 || ($k == 1 && grep { $_ =~ $num } split /\Q$d\E/, $l);
        }
        my @tok = split ' ', $l;
        $shape{ws} = 1 if @tok >= 3 && (grep { $_ =~ $num || $_ eq 'NA' } @tok) * 2 >= @tok;
        for my $s (',', "\t", '|', ';', 'ws') {
          if (defined $shape{$s} && defined $prev{$s} && $shape{$s} == $prev{$s}) { $run{$s}[0]++ }
          elsif (defined $shape{$s}) { $run{$s} = [1, $i + 1] }
          else { delete $run{$s} }
          if ($run{$s} && $run{$s}[0] > $best) { ($best, $best_at, $best_kind) = (@{ $run{$s} }, $s) }
        }
        %prev = %shape;
      }
      if ($best > $N) {
        my $name = { ',' => 'comma-separated', "\t" => 'tab-separated', '|' => 'pipe-separated',
                     ';' => 'semicolon-separated', ws => 'printed (space-aligned)' }->{$best_kind};
        push @found, "$f:$best_at: $best rows of $name values from here; looks like row-level data (over MAX_TABLE_ROWS, $N)";
      }

      # Data that is not one row per line: lists of records (JSON, YAML),
      # HTML table rows (knitted reports), and long value lists (dput(), dump(),
      # column-wise JSON, embedded widget data).
      # (Notebooks are skipped here: their cells are JSON records, and the
      # outputs check above covers what they can leak.)
      my %count;
      unless ($f =~ /\.ipynb$/i) {
        %count = (
          'JSON records'      => scalar(() = $rtext =~ /\}\s*,\s*\{/g),
          'JSON array rows'   => scalar(() = $rtext =~ /\]\s*,\s*\[/g),
          'HTML table rows'   => scalar(() = $rtext =~ /<tr\b/gi),
          'YAML list records' => scalar(() = $rtext =~ /^\s*-\s+[\w"']+\s*:/mg),
        );
        my $longest = 0;
        while ($rtext =~ /(?<![\w.])((?:\s*+(?:"[^"\n]{0,80}"|-?[\w.]++)\s*+,){50,})/g) {
          my $k = $1 =~ tr/,//;
          $longest = $k if $k > $longest;
        }
        $count{'values in one list'} = $longest;
        # A lock file whose records carry package checksums lists packages, not people.
        # In a lock file, a list item that only names a package by its URL
        # (pixi's "- conda: https://..." lines, repeated in every environment)
        # is a reference, not a record. If there is at least one line holding a
        # package checksum for every two records, the JSON and YAML record
        # counts are skipped; the other counts always apply.
        # ($lock_field is set for a real uv.lock or pixi.lock: exact name and
        # the tool's first line; see %LOCK_NUMBERS.)
        if ($lock_field) {
          $count{'YAML list records'} = () = $rtext =~ /^\s*-\s+(?!(?:conda|pypi):[ \t]+\S+[ \t]*\r?$)[\w"']+\s*:/mg;
          my ($records) = sort { $b <=> $a } @count{'JSON records', 'YAML list records'};
          my $sums = () = $rtext =~ /^[^\n]*?(?:$PKG_CHECKSUM)[^\n]*/mg;   # lines holding a package checksum
          delete @count{'JSON records', 'YAML list records'} if 2 * $sums >= $records;
        }
      }
      for my $what (sort keys %count) {
        if ($count{$what} > $N) {
          push @found, "$f: $count{$what} $what; looks like row-level data (over MAX_TABLE_ROWS, $N)";
          last;
        }
      }
    }

    # A participant ID column means one row per person.
    my ($first) = grep { /\S/ } @lines;
    if (defined $first) {
      for my $d (',', "\t", '|', ';') {
        next unless $first =~ /\Q$d\E/;
        my @ids = grep { $id_col{ lc $_ } } map { s/^\s*"|"\s*$//gr =~ s/^\s+|\s+$//gr } split /\Q$d\E/, $first, -1;
        if (@ids) { push @found, "$f:1: has an ID column ('$ids[0]'); tables with participant IDs are row-level data"; last }
      }
    }
    push @problems, @found;
  }

  # Small counts in summary tables.
  if ($conf{MIN_CELL} > 0 && $f =~ m{^results/tables/[^/]+\.(csv|tsv)$}i && @lines) {
    my $sep = $f =~ /\.tsv$/i ? "\t" : ',';
    my @head = map { s/^"|"$//gr } split /\Q$sep\E/, $lines[0], -1;
    my @cols = grep { $count_col{ lc $head[$_] } } 0 .. $#head;
    ROW: for my $i (1 .. $#lines) {
      next if $lines[$i] =~ /phi-ok/;
      my @v = map { s/^"|"$//gr } split /\Q$sep\E/, $lines[$i], -1;
      for my $c (@cols) {
        my $x = ($v[$c] // '') =~ s/,//gr;
        if ($x =~ /^\d+$/ && $x > 0 && $x < $conf{MIN_CELL}) {
          push @problems, sprintf("%s:%d: count %s in column '%s' is below MIN_CELL (%s)", $f, $i + 1, $x, $head[$c], $conf{MIN_CELL});
          last ROW;
        }
      }
    }
  }
}

exit 0 unless @problems;

print STDERR "phi-guard: stopped. These look like data or PHI:\n";
# A lock file gets one note, after its last finding: phi-ok can't go in a
# file the tool rewrites. (Findings for one file come together.)
my $LOCKISH = qr{(?:^|/)(?:renv|uv|pixi|poetry|pdm|Pipfile|yarn|Cargo|Gemfile|composer|mix|flake|bun)\.lock$
                |(?:^|/)(?:package-lock|npm-shrinkwrap|packages\.lock)\.json$
                |(?:^|/)(?:pnpm-lock|conda-lock)\.ya?ml$}x;
for my $i (0 .. $#problems) {
  print STDERR "  $problems[$i]\n";
  my ($pf)   = $problems[$i] =~ /^([^:]+)/;
  my ($next) = ($problems[$i + 1] // '') =~ /^([^:]+)/;
  print STDERR "    (A lock file: never add phi-ok to it, as the tool rewrites it. What to do:\n"
             . "    https://github.com/vlmurthylab/project-template#lock-files-and-the-phi-check)\n"
    if $pf =~ $LOCKISH && ($next // '') ne $pf;
}

print STDERR <<'EOT';

Remove them, or move the data to lab storage. Then:
  - "looks like" a PHI pattern, but the line isn't about a person (a random
    seed, a published sample size): add the text phi-ok in a comment on that
    line, and say so in the commit message. Never in a lock file (see the
    note above). AI assistants add phi-ok only as AGENTS.md allows;
  - a date in an example: write it as a placeholder, <YYYY-MM-DD>; a
    date-conversion origin: a constant such as UNIX_EPOCH <- .Date(0) (see
    the README, "Dates in notes and code"); a date about the project, not a
    person: the month alone (November 2026) needs nothing;
  - a file whose name looks like PHI: rename it;
  - a notebook with outputs: clear them (for example with nbstripout);
  - a large published table that is not about individuals (a lookup table,
    genome-wide summary statistics): ask Venk to list it in ALLOW_FILES in
    phi-guard.conf.
Questions: #vlmurthylab-github.
EOT
exit 1;
