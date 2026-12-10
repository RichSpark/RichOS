// Write a pack's opening still with the launch's own decoder settings, so the
// still a launch shows from the file is the frame its movie reaches at frame 48.
#import "player.m"

int main(int argc, char **argv) {
    if (argc != 3) {
        fputs("usage: write-still MOVIE.mp4 STILL.png\n", stderr);
        return 2;
    }
    if (!richos_splash_write_still(argv[1], argv[2])) {
        fprintf(stderr, "Cannot write the opening still of %s\n", argv[1]);
        return 1;
    }
    return 0;
}
