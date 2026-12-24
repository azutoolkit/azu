# src/initializers/joobq.cr: which queue runs the job, and with how many workers
JoobQ::QueueFactory.register_job_type(EmailReceiptJob)
JoobQ.config.queue_configs["default"] = {job_class_name: "EmailReceiptJob", workers: 2, throttle: nil}

# anywhere in the app
EmailReceiptJob.enqueue(order_id: 42_i64)
