package PerlLock::CLI;
use strict;
use warnings;
use PerlLock;
use PerlLock::Env;

sub new {
    my ($class, %o) = @_;
    return bless {
        cwd    => (defined $o{cwd} ? $o{cwd} : '.'),
        out    => ($o{out} || \*STDOUT),
        err    => ($o{err} || \*STDERR),
        runner => $o{runner},
        capture => $o{capture},
        exec   => ($o{exec} || sub {
            my ($env, @cmd) = @_;
            %ENV = %$env;
            exec { $cmd[0] } @cmd;
            die "Cannot exec $cmd[0]: $!\n";
        }),
    }, $class;
}

sub run {
    my ($self, @args) = @_;
    my $cmd = @args ? shift @args : 'help';
    unless ($cmd =~ /\A[a-z]+\z/ && $self->can("cmd_$cmd")) {
        print { $self->{err} } "perllock: unknown command '$cmd'\n", $self->_usage;
        return 2;
    }
    my $method = "cmd_$cmd";
    my $rc = eval { $self->$method(@args) };
    if ($@) {
        my $e = $@;
        $e .= "\n" unless $e =~ /\n\z/;
        print { $self->{err} } "perllock: $e";
        return 1;
    }
    return $rc;
}

sub _usage { "usage: perllock <install|bundle|check|dist|exec|outdated|pack|version|help>\n" }

sub _root {
    my ($self) = @_;
    my $root = PerlLock::Env->find_root($self->{cwd});
    die "no cpanfile found in " . $self->{cwd} . " or any parent directory\n"
        unless defined $root;
    return $root;
}

sub cmd_help    { my $s = shift; print { $s->{out} } $s->_usage; return 0 }
sub cmd_version { my $s = shift; print { $s->{out} } "perllock $PerlLock::VERSION\n"; return 0 }

sub cmd_exec {
    my ($self, @cmd) = @_;
    shift @cmd if @cmd && $cmd[0] eq '--';
    die "usage: perllock exec COMMAND [ARGS...]\n" unless @cmd;
    my $root  = $self->_root;
    my $local = "$root/local";
    die "$local does not exist; run 'perllock install' first\n" unless -d $local;
    $self->{exec}->(PerlLock::Env->env_for($root), @cmd);
    return 0;
}

sub cmd_install {
    my ($self, @args) = @_;
    require Getopt::Long;
    my ($update, $cached, @without);
    Getopt::Long::GetOptionsFromArray(\@args,
        'update' => \$update, 'cached' => \$cached, 'without=s@' => \@without)
        or die "usage: perllock install [--update] [--cached] [--without PHASE[,PHASE]]\n";
    die "unexpected arguments: @args\n" if @args;
    @without = map { split /,/ } @without;
    my $root = $self->_root;
    PerlLock->new(root => $root, runner => $self->{runner})
            ->install(update => ($update ? 1 : 0), cached => ($cached ? 1 : 0), without => \@without);
    print { $self->{out} } "perllock: installed into $root/local\n";
    return 0;
}


sub cmd_pack {
    my ($self, @args) = @_;
    require Getopt::Long;
    require File::Spec;
    require PerlLock::Pack;
    my $usage = "usage: perllock pack SCRIPT -o OUTPUT [-I LIBDIR ...] "
              . "[--strip-pod] [--shake] [--include MODULE ...] [--check] [--strict-xs]\n";
    my ($out, $strip, $shake, $check, $strict_xs, @libs, @include);
    Getopt::Long::GetOptionsFromArray(\@args,
        'o|output=s' => \$out, 'I|lib=s@' => \@libs,
        'strip-pod'  => \$strip, 'shake' => \$shake,
        'include=s@' => \@include, 'check' => \$check,
        'strict-xs'  => \$strict_xs,
    ) or die $usage;
    my $script = shift @args;
    die $usage unless defined $script && defined $out;

    my $abs = sub {
        my ($p) = @_;
        return File::Spec->file_name_is_absolute($p) ? $p : File::Spec->catfile($self->{cwd}, $p);
    };
    my ($n, $st) = PerlLock::Pack->pack_script(
        script     => $abs->($script),
        libs       => [ map { $abs->($_) } @libs ],
        output     => $abs->($out),
        strip_pod  => ($strip ? 1 : 0),
        shake      => ($shake ? 1 : 0),
        include    => \@include,
        check      => (($check || $strip || $shake) ? 1 : 0),
        strict_xs  => ($strict_xs ? 1 : 0),
    );
    print { $self->{out} } sprintf(
        "perllock: packed %d modules into %s (%d -> %d bytes of module source)\n",
        $n, $out, $st->{bytes_in}, $st->{bytes_out});
    for my $w (@{ $st->{warnings} || [] }) {
        (my $msg = $w) =~ s/\s+\z//;
        print { $self->{err} } "perllock: warning: $msg\n";
    }
    return 0;
}

sub cmd_check {
    my ($self) = @_;
    require PerlLock::Check;
    my $root = $self->_root;
    my $r = PerlLock::Check->run(root => $root);
    print { $self->{out} } "note: $_\n" for @{ $r->{notes} };
    if (@{ $r->{problems} }) {
        print { $self->{out} } "problem: $_\n" for @{ $r->{problems} };
        return 1;
    }
    print { $self->{out} } "perllock: ok\n";
    return 0;
}


sub cmd_bundle {
    my ($self) = @_;
    my $root = $self->_root;
    my $n = PerlLock->new(root => $root, runner => $self->{runner})->bundle;
    print { $self->{out} } "perllock: bundled $n distributions into $root/vendor/cache\n";
    return 0;
}


sub cmd_outdated {
    my ($self, @args) = @_;
    require Getopt::Long;
    require PerlLock::Outdated;
    my $fail;
    Getopt::Long::GetOptionsFromArray(\@args, 'fail' => \$fail)
        or die "usage: perllock outdated [--fail]\n";
    my $root = $self->_root;
    my $r = PerlLock::Outdated->run(root => $root, capture => $self->{capture});

    print { $self->{out} } "note: could not look up $_\n" for @{ $r->{unknown} };
    if (@{ $r->{outdated} }) {
        for my $d (@{ $r->{outdated} }) {
            my $l = defined $d->{locked} ? $d->{locked} : '?';
            my $n = defined $d->{latest} ? $d->{latest} : '?';
            print { $self->{out} } sprintf("%-30s %s -> %s\n", $d->{dist}, $l, $n);
        }
        return $fail ? 1 : 0;
    }
    print { $self->{out} } "perllock: all dependencies are up to date\n";
    return 0;
}


sub cmd_dist {
    my ($self, @args) = @_;
    require Getopt::Long;
    require File::Spec;
    require Cwd;
    require PerlLock::Dist;
    my ($init, $name, $output, $test);
    Getopt::Long::GetOptionsFromArray(\@args,
        'init' => \$init, 'name=s' => \$name, 'output=s' => \$output, 'test' => \$test,
    ) or die "usage: perllock dist [--init [--name Module::Name]] [--output DIR] [--test]\n";

    if ($init) {
        my $dir = Cwd::abs_path($self->{cwd});
        PerlLock::Dist->init($dir, name => $name);
        print { $self->{out} } "perllock: wrote $dir/dist.json; edit author, license and repository before building\n";
        return 0;
    }

    my $root = PerlLock::Env->find_up($self->{cwd}, 'dist.json')
        or die "dist.json not found; run 'perllock dist --init'\n";
    my $out = defined $output
        ? (File::Spec->file_name_is_absolute($output) ? $output : File::Spec->catfile($self->{cwd}, $output))
        : undef;
    my $r = PerlLock::Dist->build($root, output => $out);
    print { $self->{out} } "perllock: built $r->{file}\n";
    if ($test) {
        PerlLock::Dist->run_make_test($r->{file});
        print { $self->{out} } "perllock: make test passed\n";
    }
    return 0;
}

1;
