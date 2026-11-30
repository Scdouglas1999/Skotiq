//! The Delay node's saved configuration; the registry runs it.

pub(crate) mod wire;

#[cfg(test)]
mod tests {
    use crate::instructions::execute_delay;
    use crate::node::context::ExecutionContext;
    use crate::NodeStatus;
    use std::sync::atomic::Ordering;
    use std::time::Duration;

    #[tokio::test]
    async fn pause_does_not_consume_delay_time() {
        let context = ExecutionContext::new_for_test("delay-test".to_string());
        let paused = context.is_paused.clone();
        let resume_context = context.clone();
        let task = tokio::spawn(async move {
            execute_delay(&crate::DelayConfig { seconds: 0.5 }, &context, None).await
        });

        tokio::time::sleep(Duration::from_millis(150)).await;
        paused.store(true, Ordering::Relaxed);
        tokio::time::sleep(Duration::from_millis(600)).await;
        assert!(
            !task.is_finished(),
            "a paused delay must not complete on the original wall clock"
        );

        resume_context.resume();
        let result = tokio::time::timeout(Duration::from_secs(2), task)
            .await
            .expect("resumed delay should complete")
            .expect("delay task should not panic");
        assert_eq!(result.status, NodeStatus::Success);
    }
}
