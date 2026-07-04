package queue

import (
	"context"
	"fmt"

	"github.com/Azure/azure-sdk-for-go/sdk/azidentity"
	"github.com/Azure/azure-sdk-for-go/sdk/messaging/azservicebus"
)

// sbSender is the slice of *azservicebus.Sender the publisher needs —
// an interface seam so tests can fake the SDK (mirrors capturePublisher).
type sbSender interface {
	SendMessage(ctx context.Context, message *azservicebus.Message, options *azservicebus.SendMessageOptions) error
}

// ServiceBusPublisher publishes records to an Azure Service Bus queue —
// the Azure translation of SQSPublisher. The tenant travels as an
// application property (≙ SQS message attribute). Auth is
// DefaultAzureCredential: managed identity in Container Apps, `az login`
// locally (≙ the AWS default credential chain).
type ServiceBusPublisher struct {
	sender sbSender
}

// NewServiceBusPublisher connects to <namespace> (fully-qualified, e.g.
// "foo.servicebus.windows.net") and targets <queue>.
func NewServiceBusPublisher(namespace, queue string) (*ServiceBusPublisher, error) {
	cred, err := azidentity.NewDefaultAzureCredential(nil)
	if err != nil {
		return nil, fmt.Errorf("azure credential: %w", err)
	}
	client, err := azservicebus.NewClient(namespace, cred, nil)
	if err != nil {
		return nil, fmt.Errorf("service bus client: %w", err)
	}
	sender, err := client.NewSender(queue, nil)
	if err != nil {
		return nil, fmt.Errorf("service bus sender: %w", err)
	}
	return &ServiceBusPublisher{sender: sender}, nil
}

func (p *ServiceBusPublisher) Publish(ctx context.Context, tenantID string, body []byte) error {
	err := p.sender.SendMessage(ctx, &azservicebus.Message{
		Body: body,
		ApplicationProperties: map[string]any{
			"tenant_id": tenantID,
		},
	}, nil)
	if err != nil {
		return fmt.Errorf("service bus send: %w", err)
	}
	return nil
}
