//! Reusable byte buffers for camera frame downloads.
//!
//! A vendor SDK writes each frame into a caller-provided buffer; on large
//! sensors that buffer is tens to hundreds of megabytes per exposure. The pool
//! keeps a few buffers per sensor-size bucket so back-to-back exposures reuse
//! them instead of allocating a fresh one each time.

use std::collections::HashMap;
use std::ops::{Deref, DerefMut};
use std::sync::{Arc, Mutex, OnceLock};

type Buckets = HashMap<usize, Vec<Vec<u8>>>;

/// A pool of byte buffers grouped by size bucket. A request is served from the
/// smallest bucket that fits it; one larger than every bucket gets a bucket of
/// its own size.
pub struct BytePool {
    buckets: Arc<Mutex<Buckets>>,
    sorted_sizes: Vec<usize>,
    max_per_bucket: usize,
}

impl BytePool {
    /// A pool with `initial_per_bucket` buffers allocated up front for each of
    /// `sizes`, keeping at most `max_per_bucket` returned buffers per bucket.
    pub fn new(sizes: &[usize], initial_per_bucket: usize, max_per_bucket: usize) -> Self {
        let mut sorted_sizes = sizes.to_vec();
        sorted_sizes.sort_unstable();
        let buckets = sorted_sizes
            .iter()
            .map(|&size| {
                let mut spare = Vec::with_capacity(max_per_bucket);
                spare.extend((0..initial_per_bucket).map(|_| vec![0u8; size]));
                (size, spare)
            })
            .collect();
        Self {
            buckets: Arc::new(Mutex::new(buckets)),
            sorted_sizes,
            max_per_bucket,
        }
    }

    fn bucket_for(&self, min_size: usize) -> usize {
        self.sorted_sizes
            .iter()
            .copied()
            .find(|&size| size >= min_size)
            .unwrap_or(min_size)
    }

    /// A buffer of at least `min_size` bytes, taken from the pool when its
    /// bucket has a spare. It returns itself to the pool on drop.
    pub fn get_buffer(&self, min_size: usize) -> PooledBuffer {
        let bucket = self.bucket_for(min_size);
        let spare = self
            .buckets
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .get_mut(&bucket)
            .and_then(Vec::pop);
        let buffer = match spare {
            Some(mut buffer) => {
                if buffer.len() < min_size {
                    buffer.resize(min_size, 0);
                }
                buffer
            }
            None => vec![0u8; bucket.max(min_size)],
        };
        PooledBuffer {
            buffer,
            bucket,
            max_per_bucket: self.max_per_bucket,
            pool: Arc::clone(&self.buckets),
        }
    }
}

/// A buffer on loan from a [`BytePool`], used like a byte slice.
pub struct PooledBuffer {
    buffer: Vec<u8>,
    bucket: usize,
    max_per_bucket: usize,
    pool: Arc<Mutex<Buckets>>,
}

impl PooledBuffer {
    pub fn resize(&mut self, new_len: usize) {
        self.buffer.resize(new_len, 0);
    }
}

impl Deref for PooledBuffer {
    type Target = [u8];

    fn deref(&self) -> &[u8] {
        &self.buffer
    }
}

impl DerefMut for PooledBuffer {
    fn deref_mut(&mut self) -> &mut [u8] {
        &mut self.buffer
    }
}

impl Drop for PooledBuffer {
    fn drop(&mut self) {
        let mut buffer = std::mem::take(&mut self.buffer);
        let mut buckets = self.pool.lock().unwrap_or_else(|e| e.into_inner());
        let spare = buckets.entry(self.bucket).or_default();
        if spare.len() < self.max_per_bucket {
            buffer.fill(0);
            spare.push(buffer);
        }
    }
}

static GLOBAL_U8_POOL: OnceLock<BytePool> = OnceLock::new();

/// The process's frame-download pool, bucketed by common 16-bit sensor sizes.
pub fn global_u8_pool() -> &'static BytePool {
    GLOBAL_U8_POOL.get_or_init(|| {
        BytePool::new(
            &[
                1936 * 1096 * 2, // ASI120
                2048 * 2048 * 2, // 4 MP square sensors
                4144 * 2822 * 2, // ASI2600
                4656 * 3520 * 2, // ASI6200
                6248 * 4176 * 2, // ASI2400
                9576 * 6388 * 2, // ASI128
            ],
            2,
            6,
        )
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn spare(pool: &BytePool) -> usize {
        pool.buckets.lock().unwrap().values().map(Vec::len).sum()
    }

    #[test]
    fn buffers_are_preallocated_and_reused() {
        let pool = BytePool::new(&[100, 1000], 1, 3);
        assert_eq!(spare(&pool), 2);

        let small = pool.get_buffer(50);
        assert_eq!(small.len(), 100);
        let large = pool.get_buffer(500);
        assert_eq!(large.len(), 1000);
        assert_eq!(spare(&pool), 0);

        drop(small);
        assert_eq!(spare(&pool), 1);
        let _again = pool.get_buffer(50);
        assert_eq!(spare(&pool), 0);
    }

    #[test]
    fn a_full_bucket_drops_the_returned_buffer() {
        let pool = BytePool::new(&[100], 0, 1);
        let first = pool.get_buffer(100);
        let second = pool.get_buffer(100);
        drop(first);
        drop(second);
        assert_eq!(spare(&pool), 1);
    }

    #[test]
    fn requests_round_up_to_the_smallest_fitting_bucket() {
        let pool = BytePool::new(&[100, 500, 1000], 0, 4);
        assert_eq!(pool.get_buffer(50).len(), 100);
        assert_eq!(pool.get_buffer(200).len(), 500);
        assert_eq!(pool.get_buffer(1500).len(), 1500);
    }

    #[test]
    fn a_returned_buffer_comes_back_zeroed() {
        let pool = BytePool::new(&[10], 0, 2);
        let mut buffer = pool.get_buffer(10);
        buffer.fill(7);
        drop(buffer);
        assert!(pool.get_buffer(10).iter().all(|&b| b == 0));
    }

    #[test]
    fn buffers_return_from_other_threads() {
        let pool = Arc::new(BytePool::new(&[100], 2, 10));
        let handles: Vec<_> = (0..4)
            .map(|_| {
                let pool = Arc::clone(&pool);
                std::thread::spawn(move || {
                    for _ in 0..100 {
                        let mut buffer = pool.get_buffer(50);
                        buffer[0] = 1;
                    }
                })
            })
            .collect();
        for handle in handles {
            handle.join().unwrap();
        }
        assert!(spare(&pool) >= 2);
    }
}
