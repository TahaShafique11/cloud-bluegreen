"""Local stand-in for the AWS side: what Terraform and the Lambda trigger do in the cloud.

  aws_local.py init   create the tables, queue and bucket in the emulator and load the catalog
  aws_local.py notify poll the queue and run the real Lambda handler on each message
"""
import json
import os
import sys
import time

import boto3

TABLES = ("users", "orders", "products")


def init():
    dynamodb = boto3.client("dynamodb")
    existing = dynamodb.list_tables()["TableNames"]
    for name in TABLES:
        if name not in existing:
            dynamodb.create_table(
                TableName=name,
                KeySchema=[{"AttributeName": "id", "KeyType": "HASH"}],
                AttributeDefinitions=[{"AttributeName": "id", "AttributeType": "S"}],
                BillingMode="PAY_PER_REQUEST",
            )
    with open("/local/catalog.json") as f:
        catalog = json.load(f)
    for product in catalog:
        item = {k: {"N": str(v)} if isinstance(v, int) else {"S": v} for k, v in product.items()}
        dynamodb.put_item(TableName="products", Item=item)
    boto3.client("sqs").create_queue(QueueName="orders")
    boto3.client("s3").create_bucket(Bucket="receipts")
    print(f"local AWS ready: {len(TABLES)} tables, {len(catalog)} products, 1 queue, 1 bucket")


def notify():
    sys.path.insert(0, "/local/notify")
    from handler import handler  # the same code that runs in the Lambda

    sqs = boto3.client("sqs")
    url = os.environ["QUEUE_URL"]
    print("waiting for orders", flush=True)
    while True:
        messages = sqs.receive_message(QueueUrl=url, MaxNumberOfMessages=10, WaitTimeSeconds=5).get("Messages", [])
        if not messages:
            time.sleep(0.5)
            continue
        records = [{"messageId": m["MessageId"], "body": m["Body"]} for m in messages]
        failed = {f["itemIdentifier"] for f in handler({"Records": records}, None)["batchItemFailures"]}
        for m in messages:
            if m["MessageId"] not in failed:
                sqs.delete_message(QueueUrl=url, ReceiptHandle=m["ReceiptHandle"])
        print(f"processed {len(messages)} message(s), {len(failed)} failed", flush=True)


if __name__ == "__main__":
    {"init": init, "notify": notify}[sys.argv[1]]()
