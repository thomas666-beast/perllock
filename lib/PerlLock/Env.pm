package PerlLock::Env;
use strict;
use warnings;
use Config;
use Cwd ();
use File::Basename ();
use File::Spec;

sub find_root {
    my ($class, $start) = @_;
    my $dir = Cwd::abs_path(defined $start ? $start : '.');
    return undef unless defined $dir;
    while (1) {
        return $dir if -f File::Spec->catfile($dir, 'cpanfile');
        my $parent = File::Basename::dirname($dir);
        return undef if $parent eq $dir;
        $dir = $parent;
    }
}

sub env_for {
    my ($class, $root, %o) = @_;
    my $local = defined $o{local} ? $o{local} : "$root/local";
    my $base  = $o{env} || \%ENV;
    my $sep   = $Config{path_sep};
    my %env   = %$base;

    my @libs = ("$local/lib/perl5/$Config{archname}", "$local/lib/perl5");
    my $old_lib = defined $base->{PERL5LIB} ? $base->{PERL5LIB} : '';
    $env{PERL5LIB} = join $sep, @libs, (length $old_lib ? $old_lib : ());

    my $old_path = defined $base->{PATH} ? $base->{PATH} : '';
    $env{PATH} = join $sep, "$local/bin", (length $old_path ? $old_path : ());

    $env{PERLLOCK_ROOT}  = $root;
    $env{PERLLOCK_LOCAL} = $local;
    return \%env;
}


sub find_up {
    my ($class, $start, $file) = @_;
    my $dir = Cwd::abs_path(defined $start ? $start : '.');
    return undef unless defined $dir;
    while (1) {
        return $dir if -f File::Spec->catfile($dir, $file);
        my $parent = File::Basename::dirname($dir);
        return undef if $parent eq $dir;
        $dir = $parent;
    }
}

1;
