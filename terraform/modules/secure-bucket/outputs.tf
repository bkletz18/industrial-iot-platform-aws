output "bucket_id" {
  value = aws_s3_bucket.secure.id
}

output "bucket_arn" {
  value = aws_s3_bucket.secure.arn
}

output "bucket_name" {
  value = aws_s3_bucket.secure.bucket
}
