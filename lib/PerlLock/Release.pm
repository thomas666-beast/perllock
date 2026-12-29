package PerlLock::Release;
use strict;
use warnings;
use Cwd ();
use Digest::SHA ();
use File::Path qw(make_path);
use File::Temp ();
use PerlLock::Pack;

sub _git {
    my ($root, @args) = @_;
    open my $ph, '-|', 'git', '-C', $root, @args or die "cannot run git: $!\n";
    local $/;
    my $out = <$ph>;
    close $ph;
    return ($? == 0, defined $out ? $out : '');
}

sub _git_run {
    my ($root, @args) = @_;
    system('git', '-C', $root, @args) == 0 or die "git @args failed\n";
}

sub _check_version {
    my ($v) = @_;
    die "invalid version '$v'\n" unless defined $v && $v =~ /\A\d+(?:\.\d+)*\z/;
    return $v;
}

sub version {
    my ($class, $root) = @_;
    my $file = "$root/lib/PerlLock.pm";
    open my $fh, '<', $file or die "Cannot read $file: $!\n";
    my $src = do { local $/; <$fh> };
    close $fh;
    $src =~ /^our\s+\$VERSION\s*=\s*'([^']+)'/m or die "no \$VERSION found in $file\n";
    return $1;
}

sub set_version {
    my ($class, $root, $new) = @_;
    _check_version($new);
    my $file = "$root/lib/PerlLock.pm";
    open my $in, '<', $file or die "Cannot read $file: $!\n";
    my $src = do { local $/; <$in> };
    close $in;
    $src =~ s/^(our\s+\$VERSION\s*=\s*')[^']+(')/$1$new$2/m or die "no \$VERSION found in $file\n";
    open my $out, '>', $file or die "Cannot write $file: $!\n";
    print {$out} $src;
    close $out or die "Cannot close $file: $!\n";
    return $new;
}

sub is_clean {
    my ($class, $root) = @_;
    my ($ok, $out) = _git($root, 'status', '--porcelain');
    die "git status failed in $root\n" unless $ok;
    return $out eq '';
}

sub tag_exists {
    my ($class, $root, $version) = @_;
    my ($ok, $out) = _git($root, 'tag', '-l', "v$version");
    die "git tag failed in $root\n" unless $ok;
    return $out =~ /\S/ ? 1 : 0;
}

sub run_tests {
    my ($class, $root) = @_;
    my $cwd = Cwd::getcwd();
    chdir $root or die "Cannot chdir to $root: $!\n";
    my @tests = sort glob('t/*.t');
    my $rc = system($^X, '-Ilib', '-MTest::Harness', '-e', 'runtests(@ARGV)', @tests);
    chdir $cwd;
    die "tests failed\n" unless $rc == 0;
    return scalar @tests;
}

sub build {
    my ($class, $root, $version) = @_;
    my $file = "$root/dist/perllock-$version";
    my ($n, $st) = PerlLock::Pack->pack_script(
        script    => "$root/bin/perllock",
        libs      => ["$root/lib"],
        output    => $file,
        strip_pod => 1,
        shake     => 1,
        check     => 1,
    );

    open my $fh, '<', $file or die "Cannot read $file: $!\n";
    binmode $fh;
    my $sha = Digest::SHA->new(256)->addfile($fh)->hexdigest;
    close $fh;
    my $sha_file = "$file.sha256";
    open my $sf, '>', $sha_file or die "Cannot write $sha_file: $!\n";
    print {$sf} "$sha  perllock-$version\n";
    close $sf or die "Cannot close $sha_file: $!\n";

    my $tmp = File::Temp::tempdir(CLEANUP => 1);
    my $got;
    {
        local $ENV{PERL5LIB} = '';
        $got = `cd "$tmp" && "$^X" "$file" version 2>&1`;
    }
    die "smoke test failed: expected 'perllock $version', got '$got'\n"
        unless $got eq "perllock $version\n";

    return { file => $file, sha_file => $sha_file, sha256 => $sha, modules => $n, stats => $st };
}

sub release {
    my ($class, $root, %o) = @_;

    my $version = defined $o{bump} ? _check_version($o{bump}) : $class->version($root);

    unless ($o{allow_dirty}) {
        die "working tree has uncommitted changes; commit them or use --allow-dirty\n"
            unless $class->is_clean($root);
    }
    die "tag v$version already exists\n" if $o{tag} && $class->tag_exists($root, $version);

    $class->set_version($root, $version) if defined $o{bump};
    $class->run_tests($root) unless $o{skip_tests};
    my $info = $class->build($root, $version);

    if ($o{tag}) {
        if (defined $o{bump}) {
            _git_run($root, 'add', 'lib/PerlLock.pm');
            _git_run($root, 'commit', '-q', '-m', "Release $version");
        }
        _git_run($root, 'tag', '-a', "v$version", '-m', "perllock $version");
    }
    $info->{version} = $version;
    return $info;
}

1;
