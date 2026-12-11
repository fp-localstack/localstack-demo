# --- Web front end: S3 static website -------------------------------------
#
# Plain HTML/JS/CSS from ./web, plus a generated config.js that tells the page
# where the API lives. Public-read so it can be opened straight from a browser.

locals {
  web_dir = "${path.root}/web"

  content_types = {
    html = "text/html; charset=utf-8"
    js   = "application/javascript; charset=utf-8"
    css  = "text/css; charset=utf-8"
    svg  = "image/svg+xml"
    ico  = "image/x-icon"
    png  = "image/png"
  }

  website_url = (
    var.localstack_endpoint != null
    ? "http://${aws_s3_bucket.web.id}.s3-website.localhost.localstack.cloud:4566/"
    : "http://${aws_s3_bucket_website_configuration.web.website_endpoint}/"
  )
}

resource "aws_s3_bucket" "web" {
  bucket_prefix = "${var.service_name}-${var.stage}-web-"
  force_destroy = true
  tags = {
    Service   = var.service_name
    Stage     = var.stage
    ManagedBy = "terraform"
    Component = "web"
  }
}

resource "aws_s3_bucket_website_configuration" "web" {
  bucket = aws_s3_bucket.web.id
  index_document {
    suffix = "index.html"
  }
  error_document {
    key = "index.html"
  }
}

resource "aws_s3_bucket_public_access_block" "web" {
  bucket                  = aws_s3_bucket.web.id
  block_public_acls       = true
  ignore_public_acls      = true
  block_public_policy     = false
  restrict_public_buckets = false
}

resource "aws_s3_bucket_policy" "web" {
  bucket = aws_s3_bucket.web.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "PublicReadWebsite"
      Effect    = "Allow"
      Principal = "*"
      Action    = "s3:GetObject"
      Resource  = "${aws_s3_bucket.web.arn}/*"
    }]
  })
  depends_on = [aws_s3_bucket_public_access_block.web]
}

resource "aws_s3_object" "web" {
  for_each = fileset(local.web_dir, "**")

  bucket        = aws_s3_bucket.web.id
  key           = each.value
  source        = "${local.web_dir}/${each.value}"
  etag          = filemd5("${local.web_dir}/${each.value}")
  content_type  = lookup(local.content_types, reverse(split(".", each.value))[0], "application/octet-stream")
  cache_control = "no-cache"
}

resource "aws_s3_object" "config" {
  bucket        = aws_s3_bucket.web.id
  key           = "config.js"
  content       = "window.APP_CONFIG = ${jsonencode({ apiUrl = local.api_url, stage = var.stage })};\n"
  content_type  = "application/javascript; charset=utf-8"
  cache_control = "no-cache"
}
