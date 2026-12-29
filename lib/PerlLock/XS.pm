package PerlLock::XS;
use strict;
use warnings;
use Config;
use File::Basename ();
use Cwd ();
use File::Spec ();

my @EXT = do {
    my %e = map { $_ => 1 } (qw(so bundle dll dylib sl), grep { defined && length } $Config{dlext});
    sort keys %e;
};

sub module_name {
    my ($class, $rel) = @_;
    (my $m = $rel) =~ s/\.pm\z//;
    $m =~ s{/}{::}g;
    return $m;
}

sub find_library {
    my ($class, $rel, %o) = @_;
    my $inc = $o{inc} || \@INC;
    (my $base = $rel) =~ s/\.pm\z//;
    my @parts = split m{/}, $base;
    my $leaf  = $parts[-1];
    for my $dir (grep { defined && !ref } @$inc) {
        for my $ext (@EXT) {
            my $f = File::Spec->catfile($dir, 'auto', @parts, "$leaf.$ext");
            return $f if -f $f;
        }
    }
    return;
}

sub _real {
    my ($p) = @_;
    my $r = Cwd::realpath($p);
    return defined $r ? $r : $p;
}

sub _is_core_path {
    my ($path) = @_;
    my $real = Cwd::realpath($path);
    $real = $path unless defined $real;

    my @roots = grep { defined && length } (
        @Config{qw(archlibexp privlibexp archlib privlib)},
        map { defined $INC{$_} ? File::Basename::dirname($INC{$_}) : undef } qw(Config.pm strict.pm),
    );
    for my $dir (@roots) {
        my $resolved = Cwd::realpath($dir);
        for my $cand (grep { defined } $dir, $resolved) {
            my $d = File::Spec->catdir($cand);
            return 1 if index($path, "$d/") == 0 || index($real, "$d/") == 0;
        }
    }
    return 0;
}

sub _has_marker {
    my ($path) = @_;
    open my $fh, '<', $path or return 0;
    local $/;
    my $src = <$fh>;
    close $fh;
    return 0 unless defined $src;
    $src =~ s/^__(?:END|DATA)__\b.*\z//ms;
    $src =~ s/^=[a-zA-Z]\w*.*?^=cut\s*$//msg;
    $src =~ s/^\s*#.*$//mg;
    return $src =~ /\b(?:XSLoader\s*::\s*load|DynaLoader|bootstrap\s+[\w:]+)/ ? 1 : 0;
}

sub classify {
    my ($class, $files, %o) = @_;
    my %r = (pure => [], core_xs => [], xs => [], maybe => [], exclude => []);
    for my $rel (sort keys %$files) {
        my $lib = $class->find_library($rel, inc => $o{inc});
        if ($lib) {
            my $kind = _is_core_path($lib) ? 'core_xs' : 'xs';
            push @{ $r{$kind} }, { file => $rel, module => $class->module_name($rel), library => $lib };
            push @{ $r{exclude} }, $rel;
        }
        elsif (_has_marker($files->{$rel})) {
            push @{ $r{maybe} }, { file => $rel, module => $class->module_name($rel) };
        }
        else {
            push @{ $r{pure} }, $rel;
        }
    }
    return \%r;
}

sub explain {
    my ($class, $res) = @_;
    my (@warn, $error);

    if (@{ $res->{xs} }) {
        $error = "This program depends on compiled (XS) modules, which cannot be packed\n"
               . "into a single Perl file:\n"
               . join('', map { "  - $_->{module} ($_->{library})\n" } @{ $res->{xs} })
               . "\nA single-file pack can only carry Perl source. XS modules are shared\n"
               . "libraries tied to the operating system, CPU architecture and perl version,\n"
               . "so they have to be installed on the machine that runs the file.\n"
               . "Options:\n"
               . "  1. Install these modules on the target machine (for example with perllock).\n"
               . "  2. Use a pure-Perl alternative (for example JSON::PP instead of JSON::XS).\n"
               . "  3. Use PAR::Packer, which extracts shared libraries at run time.\n"
               . "  4. Re-run with --allow-xs to build the file without them; you must then\n"
               . "     make sure they are installed on the target.\n";
    }
    if (@{ $res->{core_xs} }) {
        push @warn, "Not packed (provided by perl itself, target needs the same perl series): "
                  . join(', ', map { $_->{module} } @{ $res->{core_xs} });
    }
    if (@{ $res->{maybe} }) {
        push @warn, "May load compiled code or fall back to pure Perl at run time: "
                  . join(', ', map { $_->{module} } @{ $res->{maybe} });
    }
    return { error => $error, warnings => \@warn };
}

1;
