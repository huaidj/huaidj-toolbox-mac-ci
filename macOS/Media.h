#include <stdint.h>
int exercise_fat32(int64_t capacity, int fault, int64_t *free_bytes, int *cluster_bytes);
int io_snapshot(const char *bsd, uint64_t *media_id, uint64_t *reads, uint64_t *writes);
